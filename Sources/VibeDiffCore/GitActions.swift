import Foundation

/// What git stopped in the middle.
public enum GitOperation: Equatable, Sendable {
    case merging
    /// `branch`: the one being rebased; nil for a detached HEAD.
    case rebasing(branch: String?)
    /// Taking over a commit, or undoing one with a new commit.
    case cherryPicking, reverting

    var command: String {
        switch self {
        case .merging: "merge"
        case .rebasing: "rebase"
        case .cherryPicking: "cherry-pick"
        case .reverting: "revert"
        }
    }
}

public enum GitResult: Equatable, Sendable {
    case done
    case upToDate
    /// 0 when git resolved them all as the user did before (rerere).
    case stopped(conflicts: Int)
}

/// What a push of the current branch would do, by what the remote just said.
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
    /// Commits of the remote branch whose exact change the local one does not have: a force push loses them.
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

/// Ends a fetch, a push or a commit before it is done.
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
    var objects: [Int: String] = [:]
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
        return exists("MERGE_HEAD") ? .merging : exists("CHERRY_PICK_HEAD") ? .cherryPicking : exists("REVERT_HEAD") ? .reverting : nil
    }

    /// Differs between two operations, so that an answer about one is never used for the next.
    public func operationID() -> String? {
        for names in [["rebase-merge/orig-head", "rebase-merge/onto"], ["rebase-apply/orig-head", "rebase-apply/onto"], ["MERGE_HEAD"], ["CHERRY_PICK_HEAD"], ["REVERT_HEAD"]] {
            let texts = names.compactMap { try? String(contentsOf: layout.gitDirectory.appendingPathComponent($0), encoding: .utf8) }
            if texts.count == names.count { return texts.joined() }
        }
        return nil
    }

    func unmergedFiles() async throws -> [UnmergedFile] {
        var files: [UnmergedFile] = []
        for entry in Self.splitFields(try await run(["ls-files", "--unmerged", "-z"])) {
            // "mode object stage<TAB>path"
            let parts = entry.split(separator: "\t", maxSplits: 1).map(String.init)
            let fields = parts[0].split(separator: " ")
            guard parts.count == 2, fields.count == 3, let stage = Int(fields[2]) else { continue }
            if files.last?.path != parts[1] { files.append(UnmergedFile(path: parts[1])) }
            files[files.count - 1].objects[stage] = String(fields[1])
            if !fields[0].hasPrefix("100") { files[files.count - 1].isRegular = false }
        }
        return files
    }

    // MARK: Merge and rebase

    /// `current`: the branch the user was asked about; refused when another one is checked out by now.
    public func merge(_ branch: Branch, into current: String? = nil, options: Set<PullOption> = [], environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        try await git.requireReady(on: current)
        if try await git.isAncestor(branch.reference, of: "HEAD") { return .upToDate }
        // The result as a tree: the files it has and HEAD has not are the ones git will write over whatever is there.
        let output = try await git.run(["merge-tree", "--write-tree", "--no-messages", "--name-only", "-z", "HEAD", branch.reference], allowedExitCodes: [0, 1])
        guard let tree = Self.splitFields(output).first else { throw GitError(message: "Unexpected output from git merge-tree") }
        try await git.refuseUntrackedFiles(at: try await git.filesAdded(by: tree))
        // Its name is in the message, so not the full reference.
        let name = Self.text(try await git.run(["rev-parse", "--abbrev-ref=strict", branch.reference]))
        let way = options.contains(.squash) ? ["--squash"] : [options.contains(.noCommit) ? "--no-commit" : "--commit", "--no-squash"]
        let forward = [PullOption.onlyForward, .alwaysMerge].filter(options.contains).map(\.rawValue)
        return try await git.advance(["merge"] + way + forward + ["--no-edit", "--no-autostash", "--no-overwrite-ignore", name], environment: environment)
    }

    /// Puts the current branch on top of `branch`.
    public func rebase(onto branch: Branch, current: String? = nil, environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        try await git.requireReady(on: current)
        // Git itself would go on and flatten merges.
        if try await git.isAncestor(branch.reference, of: "HEAD") { return .upToDate }
        // Also what the commits write on the way and a later one deletes or stops tracking.
        let passing = try await git.run(["log", "--format=", "--no-show-signature", "--raw", "--no-renames", "--diff-filter=d", "-z", "\(branch.reference)..HEAD"])
        try await git.refuseUntrackedFiles(at: try await git.filesAdded(by: branch.reference) + Self.files(inRaw: passing))
        return try await git.advance(["rebase", "--no-autostash", "--no-fork-point", branch.reference], environment: environment)
    }

    /// Marks the files that are clearly resolved and goes on; throws when others are left. `id`: see `operationID`.
    public func continueOperation(_ id: String? = nil, environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        let operation = try requireOperation(id)
        let files = try await git.unmergedFiles()
        let (marked, undecided) = try await git.unresolved(files)
        guard marked.isEmpty, undecided.isEmpty else {
            var parts: [String] = []
            if !marked.isEmpty { parts.append("These files still have conflict markers:\n\(Self.list(marked))") }
            if !undecided.isEmpty {
                parts.append("Git cannot see from these files how you decided. Run \u{201C}git add\u{201D} in the terminal to keep a file as it is, or \u{201C}git rm\u{201D} to delete it:\n\(Self.list(undecided))")
            }
            throw GitError(message: parts.joined(separator: "\n\n"))
        }
        if case .rebasing = operation { try await git.refuseUntrackedFiles(at: try await git.filesOfRemainingCommits()) }
        try await add(files.map(\.path), environment: environment)
        return try await git.advance([operation.command, "--continue"], environment: environment)
    }

    /// Back to where the branch was. What was resolved or changed since is lost.
    public func abortOperation(_ id: String? = nil, environment: [String: String]) async throws {
        let git = reading(with: environment)
        let operation = try requireOperation(id)
        guard operation == .merging else {
            try await change([operation.command, "--abort"], environment: environment)
            return
        }
        // Git refuses when a file that the merge wrote was edited since. One that was edited before has no merged version, so it is not among these.
        let merged = Set(Self.splitFields(try await git.runOnIndexCopy(["diff", "--cached", "--name-only", "--no-renames", "--no-ext-diff", "-z", "HEAD", "--"])))
        let edited = Self.splitFields(try await git.runOnIndexCopy(["diff", "--name-only", "--no-renames", "--no-ext-diff", "-z", "--"]))
        let unmerged = Set(try await git.unmergedFiles().map(\.path))
        try await add(edited.filter { merged.contains($0) && !unmerged.contains($0) }, environment: environment)
        try await change(["merge", "--abort"], environment: environment)
    }

    func add(_ paths: [String], environment: [String: String]) async throws {
        guard !paths.isEmpty else { return }
        try await change(["add"], on: paths, environment: environment)
    }

    func change(_ arguments: [String], on paths: [String], environment: [String: String], stopper: GitStopper? = nil) async throws {
        // Through a file: a command line holds only some thousand.
        let file = scratchDirectory.appendingPathComponent("vibediff-paths-\(UUID().uuidString)")
        try Data(paths.flatMap { Array($0.utf8) + [0] }).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await change(["--literal-pathspecs"] + arguments + ["--pathspec-from-file=\(file.path)", "--pathspec-file-nul"], environment: environment, stopper: stopper)
    }

    // MARK: Commit

    /// Commits these files as they are on disk; what else is staged stays staged. `current`: where the user was when asked.
    public func commit(_ files: [ChangedFile], message: String, on current: GitHead? = nil, amends: Bool = false, environment: [String: String], stopper: GitStopper? = nil) async throws {
        let git = reading(with: environment)
        if operation() != nil { throw GitError(message: "A \(operation()?.command ?? "merge") is still going on. Continue or abort it first.") }
        if let current, try await git.head() != current {
            throw GitError(message: "Another branch or commit is checked out by now. Nothing was committed.")
        }
        guard !files.isEmpty || amends else { throw GitError(message: "No file is chosen.") }
        // Git would put back what is still on disk: a file it stopped tracking, such as `.env`, or a name that changed only in case.
        let kept = files.compactMap { $0.status == .deleted ? $0.path : $0.oldPath }.filter { path in
            var info = stat()
            return lstat(layout.root.path + "/" + path, &info) == 0 && info.st_mode & S_IFMT != S_IFDIR
        }
        guard kept.isEmpty else {
            throw GitError(message: "Git does not track these names any more, but their files are still there. Uncheck them, or commit what is staged in the terminal with \u{201C}git commit\u{201D}:\n\(Self.list(kept))")
        }
        var new: [String] = []
        if files.contains(where: \.isUntracked) {
            let known = Set(Self.splitFields(try await git.run(["ls-files", "-z"])))
            new = files.filter { $0.isUntracked && !known.contains($0.path) }.map(\.path)
        }
        let text = scratchDirectory.appendingPathComponent("vibediff-message-\(UUID().uuidString)")
        try Data(message.utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: text) }
        do {
            try await add(new, environment: environment)
            // A line that begins with # is part of the message.
            let arguments = ["commit", "--only", "--cleanup=whitespace", "--file=\(text.path)"] + (amends ? ["--amend"] : [])
            // Without files only the message changes.
            if files.isEmpty { return _ = try await change(arguments, environment: environment, stopper: stopper) }
            try await change(arguments, on: files.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) },
                             environment: environment, stopper: stopper)
        } catch {
            if !new.isEmpty { try? await change(["reset", "-q"], on: new, environment: environment) }
            throw error
        }
    }

    /// What a stopped rebase will still write.
    private func filesOfRemainingCommits() async throws -> [String] {
        let todo = (try? String(contentsOf: layout.gitDirectory.appendingPathComponent("rebase-merge/git-rebase-todo"), encoding: .utf8)) ?? ""
        let commits = todo.split(separator: "\n").compactMap { line -> String? in
            let words = line.split(separator: " ")
            guard let command = words.first, ["pick", "p", "reword", "r", "edit", "e", "squash", "s", "fixup", "f"].contains(command) else { return nil }
            return words.dropFirst().first { $0.count >= 4 && $0.allSatisfy(\.isHexDigit) }.map(String.init)
        }
        guard !commits.isEmpty else { return [] }
        return Self.files(inRaw: try await run(["log", "--no-walk=unsorted", "--stdin", "--format=", "--no-show-signature", "--raw", "--no-renames", "--diff-filter=d", "-z"],
                                               input: Data((commits.joined(separator: "\n") + "\n").utf8)))
    }

    func requireReady(on current: String?) async throws {
        if operation() != nil { throw GitError(message: "A \(operation()?.command ?? "merge") is still going on. Continue or abort it first.") }
        guard try await headCommit() != nil else { throw GitError(message: "This branch has no commits yet.") }
        if let current, try await head() != .branch(current) {
            throw GitError(message: "\u{201C}\(current)\u{201D} is not the current branch any more. Nothing was changed.")
        }
    }

    private func requireOperation(_ id: String?) throws -> GitOperation {
        guard let operation = operation(), id == nil || id == operationID() else {
            throw GitError(message: "That has ended in the meantime. Nothing was changed.")
        }
        return operation
    }

    func isAncestor(_ commit: String, of other: String) async throws -> Bool {
        // The exit status tells, and `run` gives only the output.
        Self.text(try await run(["rev-list", "--count", "--max-count=1", commit, "--not", other, "--"])) == "0"
    }

    /// Runs a command that may stop with conflicts, which is no failure.
    func advance(_ arguments: [String], environment: [String: String], editors: (todo: String, message: String)? = nil) async throws -> GitResult {
        do {
            try await change(arguments, environment: environment, editors: editors)
            return .done
        } catch let error as GitError {
            guard operation() != nil else { throw error }
            let count = try await unmergedFiles().count
            guard count > 0 || error.message.contains("CONFLICT (") else { throw error }
            return .stopped(conflicts: count)
        }
    }

    func filesAdded(by tree: String) async throws -> [String] {
        Self.files(inRaw: try await run(["diff-tree", "-r", "--raw", "--no-renames", "--diff-filter=A", "-z", "HEAD", tree]))
    }

    /// The paths of git's raw diff format, without submodules: git leaves their folders alone.
    static func files(inRaw output: Data) -> [String] {
        let fields = splitFields(output)
        return fields.indices.dropLast().compactMap { index in
            let parts = fields[index].drop { $0.isNewline }.split(separator: " ")
            guard parts.count == 5, parts[0].hasPrefix(":") else { return nil }
            return parts[1] == "160000" ? nil : fields[index + 1]
        }
    }

    /// Git refuses to replace a new file, but an ignored one it replaces without a word, whatever `--no-overwrite-ignore`
    /// says (2.54). What is ignored can change on the way, so nothing that git does not track may be in the way.
    func refuseUntrackedFiles(at paths: [String]) async throws {
        var kinds: [String: mode_t] = [:]
        func kind(_ path: String) -> mode_t {
            if let known = kinds[path] { return known }
            var info = stat()
            let kind = lstat(layout.root.path + "/" + path, &info) == 0 ? info.st_mode & S_IFMT : 0
            kinds[path] = kind
            return kind
        }
        var files: Set<String> = [], folders: [String] = []
        for path in Set(paths) {
            // From the top: what lies behind a link is somewhere else, and the link itself is what git replaces.
            let ends = path.indices.filter { path[$0] == "/" } + [path.endIndex]
            for end in ends {
                let part = String(path[..<end]), kind = kind(part)
                if kind == S_IFDIR {
                    if end == path.endIndex { folders.append(path) }
                    continue
                }
                if kind != 0 { files.insert(part) }
                break
            }
        }
        guard !files.isEmpty || !folders.isEmpty else { return }
        // Without regard to case, as most volumes are: a file whose name changes only in case is in its own way.
        func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
        let tracked = Set(Self.splitFields(try await run(["ls-files", "-z"])).map(key))
        var blocked = Set(files.filter { !tracked.contains(key($0)) })
        for start in stride(from: 0, to: folders.count, by: 500) {
            let some = Array(folders[start..<min(start + 500, folders.count)])
            blocked.formUnion(Self.splitFields(try await run(["--literal-pathspecs", "ls-files", "--others", "-z", "--"] + some)))
        }
        guard !blocked.isEmpty else { return }
        throw GitError(message: "Git does not track these files and would replace them. Move them away first:\n\(Self.list(blocked.sorted()))")
    }

    static func list(_ paths: [String]) -> String {
        paths.prefix(8).joined(separator: "\n") + (paths.count > 8 ? "\nand \(paths.count - 8) more" : "")
    }

    /// `marked` still have conflict markers; `undecided` are conflicts that leave none, such as a file deleted on one side.
    private func unresolved(_ files: [UnmergedFile]) async throws -> (marked: [String], undecided: [String]) {
        guard !files.isEmpty else { return ([], []) }
        let names = Data(files.flatMap { Array($0.path.utf8) + [0] })
        let fields = Self.splitFields(try await run(["check-attr", "--stdin", "-z", "merge", "conflict-marker-size"], input: names))
        var special: Set<String> = []
        for index in stride(from: 0, to: fields.count - 2, by: 3) where !["unspecified", "set"].contains(fields[index + 2]) {
            special.insert(fields[index])
        }
        let hasOwnDriver = !Self.text(try await run(["config", "--get", "merge.default"], allowedExitCodes: [0, 1])).isEmpty
        var marked: [String] = [], undecided: [String] = [], clean: [UnmergedFile] = []
        for file in files {
            guard file.isRegular, file.objects[2] != nil, file.objects[3] != nil, !hasOwnDriver, !special.contains(file.path),
                  let data = Self.regularFile(layout.root.path + "/" + file.path), !data.contains(0) else {
                undecided.append(file.path)
                continue
            }
            if Self.hasConflictMarkers(data) { marked.append(file.path) } else { clean.append(file) }
        }
        // When one version, also the common one, is binary for git it leaves ours as it was, without a marker.
        for start in stride(from: 0, to: clean.count, by: 100) {
            let some = clean[start..<min(start + 100, clean.count)]
            let binary = try await binaryObjects(amongst: some.flatMap(\.objects.values))
            undecided += some.filter { !binary.isDisjoint(with: $0.objects.values) }.map(\.path)
        }
        return (marked, undecided)
    }

    private func binaryObjects(amongst objects: [String]) async throws -> Set<String> {
        let output = try await run(["cat-file", "--batch"], input: Data((objects.joined(separator: "\n") + "\n").utf8))
        var binary: Set<String> = []
        var start = output.startIndex
        // "object type size", its bytes, and a line break.
        while let end = output[start...].firstIndex(of: 0x0A) {
            let header = String(decoding: output[start..<end], as: UTF8.self).split(separator: " ")
            guard header.count == 3, let size = Int(header[2]), end + 1 + size <= output.endIndex else { break }
            // As far as git looks.
            if output[(end + 1)..<(end + 1 + min(size, 8_000))].contains(0) { binary.insert(String(header[0])) }
            start = min(end + 2 + size, output.endIndex)
        }
        return binary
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

    static let noRemote = GitError(message: "This repository has no remote. Add one in the terminal with \u{201C}git remote add origin <address>\u{201D}.")

    func remotes() async throws -> [String] {
        Self.text(try await run(["remote"])).split(separator: "\n").map(String.init)
    }

    /// Asks the remote, because what the last fetch left can be old or missing. nil when no branch is checked out.
    public func pushPlan(environment: [String: String], stopper: GitStopper) async throws -> PushPlan? {
        let git = reading(with: environment)
        guard case .branch(let branch) = try await git.head() else { return nil }
        guard let commit = try await git.headCommit() else { throw GitError(message: "\u{201C}\(branch)\u{201D} has no commits yet.") }
        let remotes = try await git.remotes()
        guard !remotes.isEmpty else { throw Self.noRemote }
        let reference = "refs/heads/" + branch
        let configured = Self.text(try await git.run(["for-each-ref", "--format=%(push:remotename)%00%(upstream)", reference]))
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        // An address in place of a name, as for a pull request from a fork; "." is this repository. The address can hold a password.
        if let name = configured.first, !name.isEmpty, name != ".", !remotes.contains(name) {
            throw GitError(message: "\u{201C}\(branch)\u{201D} belongs to an address that is no remote of this repository. Push it in the terminal with \u{201C}git push\u{201D}.")
        }
        guard let remote = remotes.first(where: { $0 == configured.first }) ?? remotes.first(where: { $0 == "origin" }) ?? (remotes.count == 1 ? remotes[0] : nil) else {
            throw GitError(message: "This repository has several remotes. Push the branch once in the terminal with \u{201C}git push -u <remote> \(branch)\u{201D}.")
        }
        // A remote can be pushed to at another address than it is fetched from.
        let addresses = [Self.text(try await git.run(["remote", "get-url", remote])), Self.text(try await git.run(["remote", "get-url", "--push", remote]))]
        let source = addresses[0] == addresses[1] ? remote : addresses[1]

        // Always the branch of the same name: one made from `origin/main` tracks that, and must not be pushed to it.
        var remoteCommit: String?, main: String?
        let answer = String(decoding: try await change(["ls-remote", "--symref", source, "HEAD", reference], environment: environment, stopper: stopper), as: UTF8.self)
        for line in answer.split(separator: "\n") {
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 2 else { continue }
            if fields[1] == reference { remoteCommit = fields[0] }
            if fields[1] == "HEAD", fields[0].hasPrefix("ref: ") { main = String(fields[0].dropFirst(5)) }
        }
        if let remoteCommit, Self.text(try await git.run(["cat-file", "-t", remoteCommit], allowedExitCodes: [0, 128])) != "commit" {
            try await change(["fetch", source, reference], environment: environment, stopper: stopper)
        }

        let new = [commit, "--not"] + (remoteCommit.map { [$0] } ?? ["--remotes=\(remote)"])
        let replaced = try await remoteCommit.mapAsync { try await git.commits([$0, "--not", commit]) } ?? []
        let ahead = try await git.commits(new)
        let lost = replaced.isEmpty || ahead.isEmpty ? [] : try await git.lostCommits(of: replaced, to: ahead)
        return PushPlan(
            branch: branch, remote: remote, commit: commit, remoteCommit: remoteCommit,
            ahead: ahead.count, behind: replaced.count, commits: try await git.subjects(of: ahead),
            lostCount: lost.count, lost: try await git.subjects(of: lost),
            isProtected: ["main", "master"].contains(branch.lowercased()) || main == reference,
            setsUpstream: configured.last?.isEmpty ?? true)
    }

    /// Those of `theirs` without a commit in `ours` that makes the very same change, down to the spaces.
    private func lostCommits(of theirs: [String], to ours: [String]) async throws -> [String] {
        // So many are not worth reading their changes.
        guard theirs.count <= 200, ours.count <= 500 else { return theirs }
        func changes(_ commits: [String]) async throws -> [String: String] {
            let patches = try await run(["log", "--no-walk=unsorted", "--stdin", "-p", "--format=commit %H", "--no-show-signature", "--no-color", "--no-ext-diff",
                                         "--no-textconv", "--no-renames", "--full-index", "--binary"], input: Data((commits.joined(separator: "\n") + "\n").utf8))
            let ids = Self.text(try await run(["patch-id", "--verbatim"], input: patches))
            return Dictionary(ids.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: " ").map(String.init)
                return fields.count == 2 ? (fields[1], fields[0]) : nil
            }, uniquingKeysWith: { $1 })
        }
        let kept = Set(try await changes(ours).values)
        let theirChanges = try await changes(theirs)
        return theirs.filter { commit in theirChanges[commit].map { !kept.contains($0) } ?? true }
    }

    func commits(_ range: [String]) async throws -> [String] {
        Self.text(try await run(["rev-list"] + range + ["--"])).split(separator: "\n").map(String.init)
    }

    /// Of the first few.
    func subjects(of commits: [String]) async throws -> [String] {
        guard !commits.isEmpty else { return [] }
        return Self.text(try await run(["log", "--no-walk=unsorted", "--no-color", "--no-show-signature", "--format=%h %s"] + commits.prefix(Self.listedCommits) + ["--"]))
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
        // Others could not get a commit of a submodule that is only here.
        if hasSubmodules { options.append("--recurse-submodules=check") }
        if plan.setsUpstream { options.append("--set-upstream") }
        guard Self.text(try await run(["rev-parse", "--verify", "-q", reference], allowedExitCodes: [0, 1])) == plan.commit else {
            throw GitError(message: "\u{201C}\(plan.branch)\u{201D} changed in the meantime. Push again to see what would be pushed now.")
        }
        do {
            try await change(["push"] + options + [plan.remote, "\(reference):\(reference)"], environment: environment, stopper: stopper)
        } catch let error as GitError where ["(fetch first)", "(non-fast-forward)", "(stale info)"].contains(where: error.message.contains) {
            throw GitError(message: "\u{201C}\(plan.branch)\u{201D} changed on \(plan.remote) in the meantime. Nothing was pushed. Push again to see what would be pushed now.\n\n" + error.message)
        }
    }

    // MARK: Running

    /// Runs git as in the user's terminal: with the hooks, and with `environment`, the login shell's, through whose PATH
    /// hooks and filters such as Git LFS are found.
    /// Returns what it printed; `reportsOutput` puts that into an error as well.
    @discardableResult
    func change(_ arguments: [String], environment: [String: String], reportsOutput: Bool = true, editors: (todo: String, message: String)? = nil, stopper: GitStopper? = nil) async throws -> Data {
        var environment = environment.filter { !Self.repositoryVariables.contains($0.key) }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // Messages are taken as git proposes them.
        environment["GIT_EDITOR"] = editors?.message ?? "true"
        environment["GIT_SEQUENCE_EDITOR"] = editors?.todo ?? "true"
        let complete = environment, root = layout.root, scratch = scratchDirectory
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try Self.changeBlocking(arguments, in: root, environment: complete, scratch: scratch, reportsOutput: reportsOutput, stopper: stopper)
                })
            }
        }
    }

    /// The output goes to files: a program that a hook leaves running would hold a pipe open.
    private static func changeBlocking(_ arguments: [String], in root: URL, environment: [String: String], scratch: URL,
                                       reportsOutput: Bool, stopper: GitStopper?) throws -> Data {
        let files = ["out", "err"].map { scratch.appendingPathComponent("vibediff-git-\(UUID().uuidString).\($0)") }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        guard files.allSatisfy({ FileManager.default.createFile(atPath: $0.path, contents: nil) }) else {
            throw GitError(message: "Could not write to \(scratch.path).")
        }
        let handles = try files.map { try FileHandle(forWritingTo: $0) }
        defer { handles.forEach { try? $0.close() } }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-c", "core.fsmonitor=false", "-c", "core.precomposeunicode=true"] + arguments
        process.currentDirectoryURL = root
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handles[0]
        process.standardError = handles[1]
        do {
            if let stopper { try stopper.run(process) } else { try process.run() }
        } catch let error as CancellationError {
            throw error
        } catch {
            throw GitError(message: error.localizedDescription)
        }
        process.waitUntilExit()
        let output = (try? Data(contentsOf: files[0])) ?? Data()
        guard process.terminationStatus == 0 else {
            if stopper?.isStopped == true { throw CancellationError() }
            throw GitError(status: process.terminationStatus, errors: (reportsOutput ? output : Data()) + ((try? Data(contentsOf: files[1])) ?? Data()))
        }
        return output
    }
}

private extension Optional where Wrapped: Sendable {
    func mapAsync<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let self else { return nil }
        return try await transform(self)
    }
}
