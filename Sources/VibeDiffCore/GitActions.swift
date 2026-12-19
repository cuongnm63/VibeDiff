import Foundation

/// A merge or a rebase that git stopped in the middle.
public enum GitOperation: Equatable, Sendable {
    case merging
    /// `branch`: the one being rebased; nil for a detached HEAD.
    case rebasing(branch: String?)
}

public enum GitResult: Equatable, Sendable {
    case done
    case upToDate
    case stopped(conflicts: Int)
}

/// What a push of the current branch would do, as far as the last fetch knows.
public struct PushPlan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case nothing
        /// The remote has commits, the branch none of its own.
        case behind
        case create, push, force
        /// It would need a force push, to a branch that never gets one.
        case protected
    }

    public let branch: String
    public let remote: String
    public let commit: String
    /// nil when the remote has no such branch.
    public let remoteCommit: String?
    public let ahead: Int
    public let behind: Int
    /// The latest of the commits to push, each as its short name and subject.
    public let commits: [String]
    /// Commits of the remote branch whose change the local one does not have: a force push loses them.
    public let lostCount: Int
    public let lost: [String]
    public let isProtected: Bool
    public let setsUpstream: Bool

    public var kind: Kind {
        if remoteCommit == nil { return .create }
        if ahead == 0 { return behind == 0 ? .nothing : .behind }
        if behind == 0 { return .push }
        return isProtected ? .protected : .force
    }
}

/// Ends a fetch or a push before it is done.
public final class GitStopper: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false

    public init() {}

    public var isStopped: Bool { lock.withLock { stopped } }

    public func stop() {
        lock.withLock {
            stopped = true
            // Foundation gives a process its own group; the connection, such as ssh, is in it.
            if let process, process.isRunning { killpg(process.processIdentifier, SIGTERM) }
        }
    }

    func run(_ process: Process) throws {
        try lock.withLock {
            if stopped { throw CancellationError() }
            try process.run()
            self.process = process
        }
    }
}

struct UnmergedFile: Equatable {
    let path: String
    /// 1 the common version, 2 ours, 3 theirs.
    var stages: Set<Int> = []
    var isRegular = true
}

extension GitClient {
    private static let listedCommits = 8

    public func operation() -> GitOperation? {
        let directory = layout.gitDirectory
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
        for folder in ["rebase-merge", "rebase-apply"] where exists(folder) && !exists(folder + "/applying") {
            let name = (try? String(contentsOf: directory.appendingPathComponent(folder + "/head-name"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .rebasing(branch: name.hasPrefix("refs/heads/") ? String(name.dropFirst(11)) : nil)
        }
        return exists("MERGE_HEAD") ? .merging : nil
    }

    func unmergedFiles() async throws -> [UnmergedFile] {
        var files: [UnmergedFile] = []
        for entry in Self.splitFields(try await run(["ls-files", "--unmerged", "-z"])) {
            // "mode object stage<TAB>path"
            let parts = entry.split(separator: "\t", maxSplits: 1).map(String.init)
            let fields = parts[0].split(separator: " ")
            guard parts.count == 2, fields.count == 3, let stage = Int(fields[2]) else { continue }
            if files.last?.path != parts[1] { files.append(UnmergedFile(path: parts[1])) }
            files[files.count - 1].stages.insert(stage)
            if !fields[0].hasPrefix("100") { files[files.count - 1].isRegular = false }
        }
        return files
    }

    // MARK: Merge and rebase

    public func merge(_ branch: Branch, environment: [String: String]) async throws -> GitResult {
        try requireNoOperation()
        if try await isAncestor(branch.reference, of: "HEAD") { return .upToDate }
        // The result as a tree: the files it has and HEAD has not are the ones git will write over whatever is there.
        let output = try await run(["merge-tree", "--write-tree", "--no-messages", "--name-only", "-z", "HEAD", branch.reference], allowedExitCodes: [0, 1])
        guard let tree = Self.splitFields(output).first else { throw GitError(message: "Unexpected output from git merge-tree") }
        try await refuseIgnoredFiles(amongst: try await filesAdded(by: tree))
        // Its name is in the message, so not the full reference.
        let name = Self.text(try await run(["rev-parse", "--abbrev-ref=strict", branch.reference]))
        return try await advance(["merge", "--no-edit", "--no-autostash", "--no-overwrite-ignore", name], environment: environment)
    }

    /// Puts the current branch on top of `branch`.
    public func rebase(onto branch: Branch, environment: [String: String]) async throws -> GitResult {
        try requireNoOperation()
        // Git itself would go on and flatten merges.
        if try await isAncestor(branch.reference, of: "HEAD") { return .upToDate }
        // Also the files that one of the commits adds and a later one deletes: git writes them on the way.
        let passing = try await run(["log", "--format=", "--name-only", "--no-renames", "--diff-filter=A", "-z", "\(branch.reference)..HEAD"])
        let tracked = Set(Self.splitFields(try await run(["ls-tree", "-r", "--name-only", "-z", "HEAD"])))
        let added = try await filesAdded(by: branch.reference) + Self.splitFields(passing).filter { !tracked.contains($0) }
        try await refuseIgnoredFiles(amongst: added)
        return try await advance(["rebase", "--no-autostash", "--no-fork-point", branch.reference], environment: environment)
    }

    /// Marks the files that are clearly resolved and goes on; throws when others are left.
    public func continueOperation(environment: [String: String]) async throws -> GitResult {
        guard let operation = operation() else { throw GitError(message: "No merge or rebase is going on any more.") }
        let files = try await unmergedFiles()
        let (marked, undecided) = try await unresolved(files)
        guard marked.isEmpty, undecided.isEmpty else {
            var parts: [String] = []
            if !marked.isEmpty { parts.append("These files still have conflict markers:\n\(Self.list(marked))") }
            if !undecided.isEmpty {
                parts.append("Git cannot see from these files how you decided. Run \u{201C}git add\u{201D} in the terminal to keep a file as it is, or \u{201C}git rm\u{201D} to delete it:\n\(Self.list(undecided))")
            }
            throw GitError(message: parts.joined(separator: "\n\n"))
        }
        if !files.isEmpty { try await change(["--literal-pathspecs", "add", "--"] + files.map(\.path), environment: environment) }
        return try await advance([operation == .merging ? "merge" : "rebase", "--continue"], environment: environment)
    }

    /// Back to where the branch was. What was resolved is lost.
    public func abortOperation(environment: [String: String]) async throws {
        guard let operation = operation() else { return }
        try await change([operation == .merging ? "merge" : "rebase", "--abort"], environment: environment)
    }

    private func requireNoOperation() throws {
        if operation() != nil { throw GitError(message: "A merge or rebase is still going on. Continue or abort it first.") }
    }

    private func isAncestor(_ commit: String, of other: String) async throws -> Bool {
        // The exit status tells, and `run` gives only the output.
        Self.text(try await run(["rev-list", "--count", "--max-count=1", commit, "--not", other, "--"])) == "0"
    }

    /// Runs a command that may stop with conflicts, which is no failure.
    private func advance(_ arguments: [String], environment: [String: String]) async throws -> GitResult {
        do {
            try await change(arguments, environment: environment)
            return .done
        } catch let error as GitError {
            guard operation() != nil, case let count = try await unmergedFiles().count, count > 0 else { throw error }
            return .stopped(conflicts: count)
        }
    }

    private func filesAdded(by tree: String) async throws -> [String] {
        Self.splitFields(try await run(["diff-tree", "-r", "--name-only", "--no-renames", "--diff-filter=A", "-z", "HEAD", tree]))
    }

    /// Git refuses to replace a file it does not know, but an ignored one it replaces without a word, whatever
    /// `--no-overwrite-ignore` says (2.54).
    private func refuseIgnoredFiles(amongst added: [String]) async throws {
        let present = added.filter { path in
            var info = stat()
            // ENOTDIR: a file is where a folder must be.
            return lstat(layout.root.path + "/" + path, &info) == 0 || errno == ENOTDIR
        }
        guard !present.isEmpty else { return }
        let output = try await run(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory", "-z"])
        // Without regard to case, as most volumes are.
        func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
        func folders(_ path: String) -> [String] {
            path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
        }
        let ignored = Set(Self.splitFields(output).map { key($0.hasSuffix("/") ? String($0.dropLast()) : $0) })
        let above = Set(ignored.flatMap(folders))
        let blocked = present.filter { path in
            let path = key(path)
            return ignored.contains(path) || above.contains(path) || folders(path).contains { ignored.contains($0) }
        }
        guard !blocked.isEmpty else { return }
        throw GitError(message: "Git would replace these ignored files without asking. Move them away first:\n\(Self.list(blocked))")
    }

    private static func list(_ paths: [String]) -> String {
        paths.prefix(8).joined(separator: "\n") + (paths.count > 8 ? "\nand \(paths.count - 8) more" : "")
    }

    /// `marked` still have conflict markers; `undecided` are conflicts that leave none, such as a file deleted on one side.
    private func unresolved(_ files: [UnmergedFile]) async throws -> (marked: [String], undecided: [String]) {
        guard !files.isEmpty else { return ([], []) }
        let output = try await run(["check-attr", "-z", "merge", "conflict-marker-size", "--"] + files.map(\.path))
        let fields = Self.splitFields(output)
        var special: Set<String> = []
        for index in stride(from: 0, to: fields.count - 2, by: 3) where !["unspecified", "set"].contains(fields[index + 2]) {
            special.insert(fields[index])
        }
        var marked: [String] = [], undecided: [String] = []
        for file in files {
            guard file.isRegular, file.stages.isSuperset(of: [2, 3]), !special.contains(file.path),
                  let data = Self.regularFile(layout.root.path + "/" + file.path), !data.contains(0) else {
                undecided.append(file.path)
                continue
            }
            if Self.hasConflictMarkers(data) { marked.append(file.path) }
        }
        return (marked, undecided)
    }

    private static func regularFile(_ path: String) -> Data? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    }

    static func hasConflictMarkers(_ data: Data) -> Bool {
        ["<<<<<<<", "|||||||", ">>>>>>>"].contains { marker in
            data.starts(with: Data(marker.utf8)) || data.range(of: Data(("\n" + marker).utf8)) != nil
        }
    }

    // MARK: Fetch and push

    public func fetch(environment: [String: String], stopper: GitStopper) async throws {
        guard !(try await remotes()).isEmpty else { throw Self.noRemote }
        try await change(["fetch", "--all"], environment: environment, stopper: stopper)
    }

    private static let noRemote = GitError(message: "This repository has no remote. Add one in the terminal with \u{201C}git remote add origin <address>\u{201D}.")

    private func remotes() async throws -> [String] {
        Self.text(try await run(["remote"])).split(separator: "\n").map(String.init)
    }

    /// nil when no branch is checked out.
    public func pushPlan() async throws -> PushPlan? {
        guard case .branch(let branch) = try await head() else { return nil }
        guard let commit = try await headCommit() else { throw GitError(message: "\u{201C}\(branch)\u{201D} has no commits yet.") }
        let remotes = try await remotes()
        guard !remotes.isEmpty else { throw Self.noRemote }
        let configured = Self.text(try await run(["for-each-ref", "--format=%(push:remotename)%00%(upstream)", "refs/heads/" + branch]))
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard let remote = remotes.first(where: { $0 == configured.first }) ?? remotes.first(where: { $0 == "origin" }) ?? (remotes.count == 1 ? remotes[0] : nil) else {
            throw GitError(message: "This repository has several remotes. Push the branch once in the terminal with \u{201C}git push -u <remote> \(branch)\u{201D}.")
        }

        // Always the branch of the same name: one made from `origin/main` tracks that, and must not be pushed to it.
        let tracking = "refs/remotes/\(remote)/\(branch)"
        let remoteCommit = Self.text(try await run(["rev-parse", "--verify", "-q", tracking + "^{commit}"], allowedExitCodes: [0, 1]))
        let main = Self.text(try await run(["symbolic-ref", "-q", "refs/remotes/\(remote)/HEAD"], allowedExitCodes: [0, 1]))
        let new = remoteCommit.isEmpty ? [commit, "--not", "--remotes=\(remote)"] : [commit, "--not", remoteCommit]
        let gone = ["--right-only", "--cherry-pick", "\(commit)...\(remoteCommit)"]
        return PushPlan(
            branch: branch, remote: remote, commit: commit, remoteCommit: remoteCommit.isEmpty ? nil : remoteCommit,
            ahead: try await count(new),
            behind: remoteCommit.isEmpty ? 0 : try await count([remoteCommit, "--not", commit]),
            commits: try await subjects(new),
            lostCount: remoteCommit.isEmpty ? 0 : try await count(gone),
            lost: remoteCommit.isEmpty ? [] : try await subjects(gone),
            isProtected: ["main", "master"].contains(branch.lowercased()) || main == tracking,
            setsUpstream: configured.last?.isEmpty ?? true)
    }

    private func count(_ range: [String]) async throws -> Int {
        Int(Self.text(try await run(["rev-list", "--count"] + range + ["--"]))) ?? 0
    }

    private func subjects(_ range: [String]) async throws -> [String] {
        Self.text(try await run(["log", "--no-color", "--no-show-signature", "--format=%h %s", "--max-count=\(Self.listedCommits)"] + range + ["--"]))
            .split(separator: "\n").map(String.init)
    }

    /// Does what `plan` says and nothing else: git refuses if the remote branch moved, and this if the local one did.
    public func push(_ plan: PushPlan, environment: [String: String], stopper: GitStopper) async throws {
        let reference = "refs/heads/" + plan.branch
        var options: [String] = []
        switch plan.kind {
        case .create, .push: break
        case .force: options.append("--force-with-lease=\(reference):\(plan.remoteCommit ?? "")")
        case .nothing, .behind, .protected: throw GitError(message: "There is nothing to push.")
        }
        if plan.setsUpstream { options.append("--set-upstream") }
        guard Self.text(try await run(["rev-parse", "--verify", "-q", reference], allowedExitCodes: [0, 1])) == plan.commit else {
            throw GitError(message: "\u{201C}\(plan.branch)\u{201D} changed in the meantime. Push again to see what would be pushed now.")
        }
        do {
            try await change(["push"] + options + [plan.remote, "\(reference):\(reference)"], environment: environment, stopper: stopper)
        } catch let error as GitError where ["(fetch first)", "(non-fast-forward)", "(stale info)"].contains(where: error.message.contains) {
            throw GitError(message: "\(plan.remote) has commits that are not here. Fetch first, then merge or rebase.\n\n" + error.message)
        }
    }

    // MARK: Running

    /// Runs git as in the user's terminal: with the hooks, and with `environment`, the login shell's, through whose PATH
    /// hooks and filters such as Git LFS are found.
    func change(_ arguments: [String], environment: [String: String], keepsOutput: Bool = true, stopper: GitStopper? = nil) async throws {
        var environment = environment.filter { !Self.repositoryVariables.contains($0.key) }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // Messages are taken as git proposes them.
        environment["GIT_EDITOR"] = "true"
        environment["GIT_SEQUENCE_EDITOR"] = "true"
        let complete = environment, root = layout.root, scratch = scratchDirectory
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try Self.changeBlocking(arguments, in: root, environment: complete, scratch: scratch, keepsOutput: keepsOutput, stopper: stopper)
                })
            }
        }
    }

    /// The output goes to a file: a program that a hook leaves running would hold a pipe open.
    private static func changeBlocking(_ arguments: [String], in root: URL, environment: [String: String], scratch: URL,
                                       keepsOutput: Bool, stopper: GitStopper?) throws {
        let file = scratch.appendingPathComponent("vibediff-git-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw GitError(message: "Could not write to \(scratch.path).")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-c", "core.fsmonitor=false", "-c", "core.precomposeunicode=true"] + arguments
        process.currentDirectoryURL = root
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = keepsOutput ? output : FileHandle.nullDevice
        process.standardError = output
        do {
            if let stopper { try stopper.run(process) } else { try process.run() }
        } catch let error as CancellationError {
            throw error
        } catch {
            throw GitError(message: error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            if stopper?.isStopped == true { throw CancellationError() }
            throw GitError(status: process.terminationStatus, errors: (try? Data(contentsOf: file)) ?? Data())
        }
    }
}
