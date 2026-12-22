import Foundation

/// A file as one commit or a pull request changed it.
public struct FileRevision: Hashable, Sendable {
    public let commit: String
    /// nil for the first commit; for a pull request where its branch began.
    public let parent: String?
    /// Its commits are on GitHub and need not be here.
    public let pullRequest: PullRequestID?
    public var shortCommit: String { String(commit.prefix(7)) }
    public var label: String { pullRequest?.label ?? "@ \(shortCommit)" }

    public init(commit: String, parent: String?, pullRequest: PullRequestID? = nil) {
        self.commit = commit
        self.parent = parent
        self.pullRequest = pullRequest
    }
}

public struct CommitReference: Equatable, Sendable {
    public enum Kind: Sendable { case head, branch, remote, tag }
    public let kind: Kind
    public let name: String
}

public struct Commit: Equatable, Sendable {
    public let id: String
    public let parents: [String]
    public let author: String
    public let date: Date
    public let references: [CommitReference]
    public let subject: String
    /// In the history of a file: what this commit did to it, under the name it had.
    public let file: ChangedFile?
    public var shortID: String { String(id.prefix(7)) }
    public var revision: FileRevision { FileRevision(commit: id, parent: parents.first) }
}

public enum HistoryScope: Equatable, Sendable {
    case all
    /// By its full reference.
    case branch(String)
    /// Also under earlier names.
    case file(String)
    /// Lines from 1, as they are at `revision`.
    case lines(ClosedRange<Int>, path: String, revision: String)
}

/// Who wrote a line.
public enum LineAuthor: Equatable, Sendable {
    case commit(id: String, author: String, date: Date, subject: String)
    case uncommitted
}

public struct CommitMessage: Equatable, Sendable {
    public let email: String
    public let text: String
}

extension GitClient {
    /// Everyone with a commit among the latest ones that a branch holds.
    public func authors(amongLatest count: Int = 20_000) async throws -> [String] {
        guard try await headCommit() != nil else { return [] }
        let output = try await run(["log", "-z", "--no-color", "--no-show-signature", "--format=%aN", "--max-count=\(count)", "--branches", "--remotes", "HEAD", "--"])
        return Set(Self.splitFields(output)).filter { !$0.isEmpty }.sorted(by: BranchFolder.isBefore)
    }

    /// A basic regular expression that stands for the text itself.
    private static func escaped(_ text: String) -> String { text.replacing(/[\\.*\[\]^$]/) { "\\" + $0.output } }

    /// The newest commits first. `containing`: in the message, without regard to case, or the beginning of a commit's number. `author`: their whole name.
    public func history(_ scope: HistoryScope, containing text: String = "", by author: String? = nil, skip: Int = 0, limit: Int = 200) async throws -> [Commit] {
        guard try await headCommit() != nil else { return [] }
        let format = "--format=%x1e%H%x1f%P%x1f%an%x1f%at%x1f%D%x1f%s%x1f"
        var arguments = ["--literal-pathspecs", "log", "-z", "--no-color", "--no-show-signature", "--no-ext-diff", "--no-textconv", "--decorate=full", format,
                         "--skip=\(skip)", "--max-count=\(limit)"]
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Whatever the user's configuration says about patterns.
        if !wanted.isEmpty || author != nil { arguments.append("--basic-regexp") }
        if !wanted.isEmpty { arguments += ["-i", "--grep=\(Self.escaped(wanted))"] }
        // Not as fixed strings: the name has to begin here.
        if let author { arguments.append("--author=^\(Self.escaped(author)) <") }
        switch scope {
        // A parent never stands above its child, which the graph needs.
        case .all: arguments += ["--date-order", "--branches", "--remotes", "--tags", "HEAD", "--"]
        case .branch(let reference): arguments += ["--date-order", reference, "--"]
        case .file(let path): arguments += ["--follow", "-M", "--name-status", "HEAD", "--", path]
        case .lines(let lines, let path, let revision):
            arguments += ["--no-patch", "-L\(lines.lowerBound),\(lines.upperBound):\(path)", revision, "--"]
        }
        let found = Self.commits(in: try await run(arguments))
        guard skip == 0, author == nil, wanted.count >= 4, wanted.count <= 40, wanted.allSatisfy(\.isHexDigit) else { return found }
        let id = Self.text(try await run(["rev-parse", "--verify", "--quiet", "\(wanted)^{commit}"], allowedExitCodes: [0, 1, 128]))
        guard !id.isEmpty, !found.contains(where: { $0.id == id }) else { return found }
        return Self.commits(in: try await run(["log", "-1", "-z", "--no-color", "--no-show-signature", "--decorate=full", format, id, "--"])) + found
    }

    private static func commits(in output: Data) -> [Commit] {
        output.split(separator: 0x1E).compactMap { record in
            let fields = record.split(separator: 0x1F, maxSplits: 6, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 7, fields[0].count >= 40 else { return nil }
            let parents = fields[1].split(separator: " ").map(String.init)
            let revision = FileRevision(commit: fields[0], parent: parents.first)
            let names = fields[6].split(separator: "\0").map { $0.drop { $0.isNewline } }.filter { !$0.isEmpty }.map(String.init)
            return Commit(id: fields[0], parents: parents, author: fields[2], date: Date(timeIntervalSince1970: TimeInterval(fields[3]) ?? 0),
                          references: references(fields[4]), subject: fields[5], file: files(names, at: revision).first)
        }
    }

    /// `HEAD -> refs/heads/main, tag: refs/tags/v1, refs/remotes/origin/main`
    private static func references(_ text: String) -> [CommitReference] {
        text.components(separatedBy: ", ").flatMap { part -> [CommitReference] in
            var name = part[...], found: [CommitReference] = []
            if name == "HEAD" { return [CommitReference(kind: .head, name: "HEAD")] }
            if name.hasPrefix("HEAD -> ") {
                name = name.dropFirst(8)
                found.append(CommitReference(kind: .head, name: "HEAD"))
            }
            if name.hasPrefix("tag: ") { name = name.dropFirst(5) }
            // It only repeats another one.
            if name.hasSuffix("/HEAD") { return found }
            for (prefix, kind) in [("refs/heads/", CommitReference.Kind.branch), ("refs/remotes/", .remote), ("refs/tags/", .tag)] where name.hasPrefix(prefix) {
                found.append(CommitReference(kind: kind, name: String(name.dropFirst(prefix.count))))
            }
            return found
        }
    }

    /// Reads `--name-status -z`.
    private static func files(_ fields: [String], at revision: FileRevision) -> [ChangedFile] {
        var files: [ChangedFile] = [], index = 0
        while index + 1 < fields.count {
            let code = fields[index]
            if code.hasPrefix("R"), index + 2 < fields.count {
                files.append(ChangedFile(path: fields[index + 2], oldPath: fields[index + 1], status: .renamed, revision: revision))
                index += 3
                continue
            }
            let status: ChangedFile.Status = code.hasPrefix("A") ? .added : code.hasPrefix("D") ? .deleted : .modified
            files.append(ChangedFile(path: fields[index + 1], status: status, revision: revision))
            index += 2
        }
        return files
    }

    /// What a commit changed; a merge, compared with the branch it was made on.
    public func files(of revision: FileRevision) async throws -> [ChangedFile] {
        let output = try await run(["diff-tree", "-r", "-z", "-M", "--name-status", "--no-commit-id", "--no-ext-diff"]
            + (revision.parent.map { [$0] } ?? ["--root"]) + [revision.commit, "--"])
        return Self.files(Self.splitFields(output), at: revision)
    }

    public func message(of commit: String) async throws -> CommitMessage {
        let text = String(decoding: try await run(["log", "-1", "--no-color", "--no-show-signature", "--format=%ae%x00%B", commit, "--"]), as: UTF8.self)
        let parts = text.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
        return CommitMessage(email: String(parts[0]), text: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : "")
    }

    /// `line` from 1, in the file on disk, or as it is at `revision`.
    public func author(ofLine line: Int, path: String, revision: String? = nil) async throws -> LineAuthor {
        let output = try await run(["--literal-pathspecs", "blame", "--no-textconv", "--porcelain", "-L", "\(line),\(line)"] + (revision.map { [$0] } ?? []) + ["--", path])
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        guard let id = lines.first?.split(separator: " ").first, id.count >= 40 else { throw GitError(message: "Unexpected output from git blame") }
        if id.allSatisfy({ $0 == "0" }) { return .uncommitted }
        func field(_ name: String) -> String { lines.first { $0.hasPrefix(name + " ") }.map { String($0.dropFirst(name.count + 1)) } ?? "" }
        return .commit(id: String(id), author: field("author"), date: Date(timeIntervalSince1970: TimeInterval(field("author-time")) ?? 0), subject: field("summary"))
    }

    /// Where lines of the file on disk (from 1) are in the latest commit; nil when all of them are new.
    public func committedLines(_ lines: ClosedRange<Int>, of file: ChangedFile) async throws -> HistoryScope? {
        guard let head = try await headCommit(), case .diff(let diff) = try await load(file, since: head) else { return nil }
        guard let found = diff.oldLines(for: (lines.lowerBound - 1)..<lines.upperBound) else { return nil }
        return .lines((found.lowerBound + 1)...found.upperBound, path: file.oldPath ?? file.path, revision: head)
    }

    /// Differs when a branch, a tag or HEAD moved.
    public func referencesState() async throws -> Data { try await run(["show-ref", "--head"], allowedExitCodes: [0, 1]) }

    // MARK: Going to a commit

    /// Without a branch, as git does for a commit. Never with an option that discards work.
    @discardableResult
    public func checkOut(_ commit: String, environment: [String: String]) async throws -> SwitchNotice? {
        try await moveHead(["--detach", commit], environment: environment) { if case .detached(let short) = $0 { commit.hasPrefix(short) } else { false } }
    }

    /// A new branch at a commit, which is then the current one.
    @discardableResult
    public func createBranch(_ name: String, at commit: String, environment: [String: String]) async throws -> SwitchNotice? {
        guard !name.hasPrefix("-"), (try? await run(["check-ref-format", "refs/heads/\(name)"])) != nil else {
            throw GitError(message: "\u{201C}\(name)\u{201D} cannot be the name of a branch.")
        }
        return try await moveHead(["--no-track", "-c", name, commit], environment: environment) { $0 == .branch(name) }
    }
}

extension FileDiff {
    /// The lines of the old version that these of the new one are or replaced; from 0.
    func oldLines(for lines: Range<Int>) -> Range<Int>? {
        var found: Range<Int>?
        func add(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            found = found.map { min($0.lowerBound, range.lowerBound)..<max($0.upperBound, range.upperBound) } ?? range
        }
        var old = 0, new = 0
        for hunk in hunks + [Hunk(old: self.old.count..<self.old.count, new: self.new.count..<self.new.count)] {
            let same = (new..<hunk.new.lowerBound).clamped(to: lines)
            add((same.lowerBound - new + old)..<(same.upperBound - new + old))
            if hunk.new.overlaps(lines) { add(hunk.old) }
            (old, new) = (hunk.old.upperBound, hunk.new.upperBound)
        }
        return found
    }
}
