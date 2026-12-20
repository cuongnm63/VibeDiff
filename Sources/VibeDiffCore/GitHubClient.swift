import Foundation

public enum GitHubProblem: Error, Equatable, Sendable {
    case notInstalled, notLoggedIn, offline, failed(String)

    public var text: String {
        switch self {
        case .notInstalled: "The GitHub CLI was not found. Install it with \u{201C}brew install gh\u{201D}, or check that your shell's PATH includes it."
        case .notLoggedIn: "The GitHub CLI is not logged in."
        case .offline: "GitHub cannot be reached."
        case .failed(let reason): reason
        }
    }
}

/// Asks GitHub through `gh`, the user's GitHub CLI, which knows their login. The app never sees it.
public struct GitHubClient: Sendable {
    private let executable: URL
    private let environment: [String: String]
    private static let timeout: Duration = .seconds(40)

    /// nil without `gh` on the PATH of `environment`, the login shell's.
    public init?(environment: [String: String]) {
        guard let executable = LoginEnvironment.executable(named: "gh", path: environment["PATH"]) else { return nil }
        self.executable = executable
        // They change what is printed, or where it goes.
        var environment = environment.filter { !["GH_DEBUG", "GH_FORCE_TTY", "CLICOLOR_FORCE", "GH_REPO"].contains($0.key) }
        environment.merge(["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"]) { $1 }
        self.environment = environment
    }

    // MARK: Reading

    public func inbox() async throws -> ReviewInbox {
        let (answer, warning) = try await ask(GitHubAnswer.Inbox.query, as: GitHubAnswer.Inbox.self)
        // A team can be asked for a pull request of the user's own.
        func rows(_ found: GitHubAnswer.Inbox.Found) -> [PullRequest] { found.nodes.compactMap { $0?.pullRequest } }
        let waiting = rows(answer.waiting).filter { $0.author != answer.viewer.login }
        return ReviewInbox(viewer: answer.viewer.login,
                           groups: [.waiting: waiting, .reviewing: rows(answer.reviewing), .own: rows(answer.own), .completed: rows(answer.completed)], warning: warning)
    }

    public func details(of id: PullRequestID) async throws -> PullRequestDetails {
        let parts = try Self.parts(id.repository)
        let (answer, warning) = try await ask(GitHubAnswer.Details.query, ["owner": parts.owner, "name": parts.name, "number": id.number], as: GitHubAnswer.Details.self)
        guard let pull = answer.repository?.pullRequest else { throw GitHubProblem.failed(warning ?? "This pull request cannot be read.") }
        return pull.details
    }

    /// What it changes, compared with where its branch began.
    public func files(of pull: PullRequestDetails) async throws -> [PullRequestFile] {
        let path = try Self.path(pull.id.repository)
        async let listed = run(["api", "\(path)/pulls/\(pull.id.number)/files?per_page=100", "--paginate", "--jq",
                                ".[] | {filename, previous_filename, status, additions, deletions}"])
        async let base = run(["api", "\(path)/compare/\(pull.baseCommit)...\(pull.headCommit)?per_page=1", "--jq", ".merge_base_commit.sha"])
        let revision = FileRevision(commit: pull.headCommit, parent: String(decoding: try await base, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), pullRequest: pull.id)
        return try await listed.split(separator: UInt8(ascii: "\n")).map { line in
            let file = try JSONDecoder().decode(GitHubAnswer.File.self, from: line)
            let status: ChangedFile.Status = switch file.status {
            case "added", "copied": .added
            case "removed": .deleted
            case "renamed": .renamed
            default: .modified
            }
            return PullRequestFile(file: ChangedFile(path: file.filename, oldPath: status == .renamed ? file.previous_filename : nil, status: status, revision: revision),
                                   additions: file.additions, deletions: file.deletions)
        }
    }

    /// One file of a pull request, read from GitHub: its commits need not be in the local repository, which stays as it is.
    public func load(_ file: ChangedFile) async throws -> LoadedFile {
        guard let revision = file.revision, let id = revision.pullRequest, let parent = revision.parent else { throw GitHubProblem.failed("This file belongs to no pull request.") }
        let empty = FileContent.text(TextLines(""))
        async let old = file.status == .added ? empty : content(of: file.oldPath ?? file.path, at: parent, in: id.repository)
        async let new = file.status == .deleted ? empty : content(of: file.path, at: revision.commit, in: id.repository)
        let (before, after) = try await (old, new)
        guard case .text(let oldLines) = before else { return .message(GitClient.message(for: before)) }
        guard case .text(let newLines) = after else { return .message(GitClient.message(for: after)) }
        let whole = FileDiff(old: oldLines, new: newLines, hunks: [Hunk(old: 0..<oldLines.count, new: 0..<newLines.count)].filter { !$0.old.isEmpty || !$0.new.isEmpty })
        guard file.status != .added, file.status != .deleted else { return .diff(whole) }
        let diff = FileDiff(old: oldLines, new: newLines, hunks: try await Self.hunks(oldLines, newLines))
        return .diff(diff.isConsistent ? diff : FileDiff(old: oldLines, new: newLines, hunks: diff.commonEnvelope()))
    }

    private static func hunks(_ old: TextLines, _ new: TextLines) async throws -> [Hunk] {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(old.text.utf8).write(to: folder.appendingPathComponent("old"))
        try Data(new.text.utf8).write(to: folder.appendingPathComponent("new"))
        let process = GitClient.process(["diff", "--no-index", "-U0", "--inter-hunk-context=0", "--no-color", "--no-ext-diff", "--no-textconv", "--", "old", "new"], in: folder, environment: [:])
        let (output, status, errors) = try await ProcessStream.run(process, into: Data()) { $0.append($1); return true }
        guard let status, status <= 1 else { throw GitError(status: status ?? 1, errors: errors) }
        return FileDiff.parseHunks(output)
    }

    private func content(of path: String, at commit: String, in repository: String) async throws -> FileContent {
        let name = path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? String($0) }.joined(separator: "/")
        let data = try await run(["api", "\(try Self.path(repository))/contents/\(name)?ref=\(commit)", "-H", "Accept: application/vnd.github.raw+json"],
                                 limit: FileContent.sizeLimit)
        return FileContent.decode(data)
    }

    // MARK: Writing

    /// In the user's name. `commit` is the one they looked at: a push in the meantime is not approved along with it.
    public func send(_ answer: ReviewAnswer, _ body: String, to id: PullRequestID, commit: String) async throws {
        let path = try Self.path(id.repository)
        if answer == .comment { return try await post(["body": body], to: "\(path)/issues/\(id.number)/comments") }
        var fields: [String: any Sendable] = ["commit_id": commit, "event": answer == .approve ? "APPROVE" : "REQUEST_CHANGES"]
        if !body.isEmpty { fields["body"] = body }
        try await post(fields, to: "\(path)/pulls/\(id.number)/reviews")
    }

    /// On lines of the changes, at the commit they were read in.
    public func comment(_ body: String, on spot: CodeSpot, of id: PullRequestID, commit: String) async throws {
        let side = spot.isOld ? "LEFT" : "RIGHT"
        var fields: [String: any Sendable] = ["body": body, "commit_id": commit, "path": spot.path, "line": spot.lines.upperBound, "side": side]
        if spot.lines.count > 1 { fields.merge(["start_line": spot.lines.lowerBound, "start_side": side]) { $1 } }
        try await post(fields, to: "\(try Self.path(id.repository))/pulls/\(id.number)/comments")
    }

    /// `comment`: the first one of a thread; GitHub takes no answers to answers.
    public func reply(_ body: String, to comment: Int64, of id: PullRequestID) async throws {
        try await post(["body": body], to: "\(try Self.path(id.repository))/pulls/\(id.number)/comments/\(comment)/replies")
    }

    private func post(_ fields: [String: any Sendable], to path: String) async throws {
        _ = try await run(["api", path, "--method", "POST"], input: JSONSerialization.data(withJSONObject: fields))
    }

    // MARK: Running gh

    /// A name goes into the path of a request, so it can be nothing but a name.
    private static func parts(_ repository: String) throws -> (owner: String, name: String) {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.allSatisfy { $0 == 0x2D || $0 == 0x2E || $0 == 0x5F || ($0 < 0x80 && Character(UnicodeScalar($0)).isLetter) || (0x30...0x39).contains($0) } }) else {
            throw GitHubProblem.failed("\u{201C}\(repository)\u{201D} is no repository.")
        }
        return (parts[0], parts[1])
    }

    private static func path(_ repository: String) throws -> String {
        let (owner, name) = try parts(repository)
        return "repos/\(owner)/\(name)"
    }

    /// An organization can keep some of it back: then there are both an answer and an error.
    private func ask<T: Decodable>(_ query: String, _ variables: [String: any Sendable] = [:], as type: T.Type) async throws -> (T, warning: String?) {
        let input = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let output = try await run(["api", "graphql"], input: input, accepts: { (try? decoder.decode(GitHubAnswer.Envelope<T>.self, from: $0))?.data != nil })
        do {
            let answer = try decoder.decode(GitHubAnswer.Envelope<T>.self, from: output)
            let message = answer.errors?.first?.message
            guard let data = answer.data else { throw GitHubProblem.failed(message ?? "GitHub gave no answer.") }
            return (data, message)
        } catch let error as DecodingError {
            throw GitHubProblem.failed("GitHub gave an answer that VibeDiff cannot read. (\(error))")
        }
    }

    private static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vibediff-github-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// `accepts`: an output that counts although gh reported an error.
    private func run(_ arguments: [String], input: Data? = nil, limit: Int = .max, accepts: @escaping @Sendable (Data) -> Bool = { _ in false }) async throws -> Data {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var arguments = arguments
        if let input {
            // Arguments could be read by every program on the machine.
            let file = folder.appendingPathComponent("input")
            try input.write(to: file)
            arguments += ["--input", file.path]
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        // Not in the project, whose repository `gh` would look at.
        process.currentDirectoryURL = folder
        nonisolated(unsafe) let started = process
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                let (output, status, errors) = try await ProcessStream.run(started, into: Data()) { $0.append($1); return $0.count <= limit }
                if status == 0 || status == nil || accepts(output) { return output }
                throw Self.problem(status: status ?? 1, String(decoding: errors, as: UTF8.self))
            }
            group.addTask {
                try await Task.sleep(for: Self.timeout)
                throw GitHubProblem.offline
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    static func problem(status: Int32, _ errors: String) -> GitHubProblem {
        if status == 4 || errors.contains("HTTP 401") { return .notLoggedIn }
        if ["error connecting to", "dial tcp", "no such host", "i/o timeout", "TLS handshake", "connection reset", "EOF"].contains(where: errors.contains) { return .offline }
        let text = errors.split(separator: "\n").map { $0.hasPrefix("gh: ") ? $0.dropFirst(4) : $0 }.joined(separator: "\n")
        return .failed(text.isEmpty ? "The GitHub CLI stopped with exit code \(status)." : text)
    }
}

extension GitClient {
    /// The repositories on GitHub that this one has as remotes, as `owner/name`.
    public func gitHubRepositories() async throws -> [String] {
        let output = Self.text(try await run(["config", "--get-regexp", #"^remote\..*\.url$"#], allowedExitCodes: [0, 1]))
        var found: [String] = []
        for line in output.split(separator: "\n") {
            guard let address = line.split(separator: " ", maxSplits: 1).last,
                  // Also `git@github.com-work:…`, a host that the SSH settings give another name.
                  let match = address.firstMatch(of: /github\.com[^:\/]*(?::\d+)?[:\/]\/?([^\/\s]+)\/([^\/\s]+?)(?:\.git)?\/?$/) else { continue }
            let name = "\(match.1)/\(match.2)"
            if !found.contains(name) { found.append(name) }
        }
        return found
    }
}
