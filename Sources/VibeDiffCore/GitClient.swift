import Foundation

public struct GitError: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    init(status: Int32, errors: Data) {
        let text = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        message = text.isEmpty ? "git exited with status \(status)" : text
    }
}

public struct ChangedFile: Hashable, Sendable {
    /// `unchanged` is for a file that was opened from a search; the list of changes never holds one.
    public enum Status: Sendable { case modified, added, deleted, renamed, unchanged }

    public let path: String
    public let oldPath: String?
    public let status: Status
    /// A merge or rebase could not join its two versions, and nobody did yet.
    public let isConflicted: Bool
    /// New, and not added to git yet.
    public let isUntracked: Bool
    /// nil: as it is on disk.
    public let revision: FileRevision?
    /// Two versions of a file differ in it; for the one on disk it is the path.
    public var id: String { revision.map { path + "\0" + $0.commit } ?? path }

    public init(path: String, oldPath: String? = nil, status: Status, isConflicted: Bool = false, isUntracked: Bool = false, revision: FileRevision? = nil) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.isConflicted = isConflicted
        self.isUntracked = isUntracked
        self.revision = revision
    }
}

public struct GitClient: Sendable {
    public let layout: RepoLayout
    var scratchDirectory = FileManager.default.temporaryDirectory
    /// Added to the app's own for reading; see `reading(with:)`.
    private var readEnvironment: [String: String] = [:]

    static let executable = URL(fileURLWithPath: "/usr/bin/git")
    private static let fixedOptions = [
        // Read-only commands would start an fsmonitor daemon, and a hook when they update an index, also a copied one.
        "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
        // Foundation passes and macOS lists names in decomposed form; git stores the composed one.
        "-c", "core.precomposeunicode=true",
    ]

    public static func open(_ folder: URL) async throws -> GitClient {
        let output = try await execute(
            ["rev-parse", "--path-format=absolute", "--show-toplevel", "--absolute-git-dir", "--git-common-dir"],
            in: folder, allowedExitCodes: [0])
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count == 3 else { throw GitError(message: "Unexpected output from git rev-parse") }
        let urls = lines.map { URL(fileURLWithPath: realPath(String($0))) }
        return GitClient(layout: RepoLayout(root: urls[0], gitDirectory: urls[1], commonDirectory: urls[2]))
    }

    public func run(_ arguments: [String], allowedExitCodes: Set<Int32> = [0]) async throws -> Data {
        try await run(arguments, allowedExitCodes: allowedExitCodes, input: nil)
    }

    func run(_ arguments: [String], allowedExitCodes: Set<Int32> = [0], environment: [String: String] = [:], input: Data?) async throws -> Data {
        try await Self.execute(arguments, in: layout.root, allowedExitCodes: allowedExitCodes,
                               environment: readEnvironment.merging(environment) { $1 }, input: input)
    }

    /// Reads as a command with this environment will: the login shell can name another git configuration than the app's.
    func reading(with environment: [String: String]) -> GitClient {
        var client = self
        client.readEnvironment = environment.filter { !Self.repositoryVariables.contains($0.key) && !Self.fixedVariables.contains($0.key) }
        return client
    }

    /// Whether any of these paths (inside the working tree) is not ignored. Tracked files count as not ignored.
    /// When git cannot answer, the answer is true: a refresh that was not needed is cheaper than a missed one.
    public func hasUnignoredPaths(_ absolutePaths: [String]) async -> Bool {
        let prefix = layout.root.path + "/"
        let relative = absolutePaths.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }
        guard !relative.isEmpty, relative.count == absolutePaths.count else { return true }
        let input = Data(relative.flatMap { Array($0.utf8) + [0] })
        do {
            // Exit status 1 means none of the paths is ignored.
            let output = try await Self.execute(
                ["check-ignore", "-z", "--stdin"], in: layout.root, allowedExitCodes: [0, 1], input: input)
            let ignored = Set(Self.splitFields(output))
            return relative.contains { !ignored.contains($0) }
        } catch {
            return true
        }
    }

    /// The commit that HEAD names, or git's empty tree in a repository without commits.
    public func headRevision() async throws -> String {
        if let commit = try await headCommit() { return commit }
        return Self.text(try await run(["hash-object", "-t", "tree", "/dev/null"]))
    }

    public func headCommit() async throws -> String? {
        let commit = Self.text(try await run(["rev-parse", "--verify", "-q", "HEAD"], allowedExitCodes: [0, 1]))
        return commit.isEmpty ? nil : commit
    }

    public func changedFiles(since base: String) async throws -> [ChangedFile] {
        async let diff = runOnIndexCopy([
            "diff", "--name-status", "-z", "-M", "--no-relative",
            "--no-color", "--no-ext-diff", "--no-textconv", base, "--",
        ])
        // `ls-files --others` never refreshes or writes the index.
        async let untracked = run(["ls-files", "--others", "--exclude-standard", "-z"])
        async let unmerged = unmergedFiles()
        return Self.merge(tracked: try await diff, untracked: try await untracked, unmerged: try await unmerged.map(\.path), in: layout.root)
    }

    /// Runs git against a temporary copy of the index. `git diff` refreshes stat data and sometimes rewrites
    /// the index even with GIT_OPTIONAL_LOCKS=0, which would make the file watcher react to our own reads.
    func runOnIndexCopy(_ arguments: [String], allowedExitCodes: Set<Int32> = [0]) async throws -> Data {
        let folder = scratchDirectory.appendingPathComponent("vibediff-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var environment: [String: String] = [:]
        let source = layout.gitDirectory.appendingPathComponent("index")
        // No index yet (fresh repository): git reads an empty one. Any other copy failure must not fall back to the real index.
        if FileManager.default.fileExists(atPath: source.path) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent("index")
                // copyItem clones the file on APFS, and a clone is reported as an event on the source: the watcher would see its own read.
                // The source's times are read first and given to the copy: git compares entry times with the index file's
                // time to find entries that may be stale, so a copy dated "now" would hide edits made right after `git add`.
                var times = stat()
                guard stat(source.path, &times) == 0,
                      copyfile(source.path, copy.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0,
                      utimensat(AT_FDCWD, copy.path, [times.st_atimespec, times.st_mtimespec], 0) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                // A locked index is never written, so no `post-index-change` hook runs, not even one from the settings.
                try Data().write(to: folder.appendingPathComponent("index.lock"))
                environment["GIT_INDEX_FILE"] = copy.path
            } catch {
                throw GitError(message: "Could not copy the git index: \(error.localizedDescription)")
            }
        }
        return try await run(arguments, allowedExitCodes: allowedExitCodes, environment: environment, input: nil)
    }

    private static func merge(tracked: Data, untracked: Data, unmerged: [String], in root: URL) -> [ChangedFile] {
        var byPath: [String: ChangedFile] = [:]
        let tokens = splitFields(tracked)
        var index = 0
        while index < tokens.count {
            let code = tokens[index]
            index += 1
            if code.hasPrefix("R"), index + 1 < tokens.count {
                byPath[tokens[index + 1]] = ChangedFile(path: tokens[index + 1], oldPath: tokens[index], status: .renamed)
                index += 2
            } else if index < tokens.count {
                let path = tokens[index]
                index += 1
                let status: ChangedFile.Status = switch code.first {
                case "A": .added
                case "D": .deleted
                default: .modified
                }
                // A conflicted file is reported once as `U` and again as its content change.
                if byPath[path] == nil || status == .modified { byPath[path] = ChangedFile(path: path, status: status) }
            }
        }
        for path in splitFields(untracked) where !path.hasSuffix("/") {
            // Removed from the index but still on disk: it exists on both sides.
            let status: ChangedFile.Status = byPath[path]?.status == .deleted ? .modified : .added
            byPath[path] = ChangedFile(path: path, status: status, isUntracked: status == .added)
        }
        for path in unmerged {
            // One that was kept as it is in HEAD is in no diff.
            let exists = FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
            let known = byPath[path]
            byPath[path] = ChangedFile(path: path, oldPath: known?.oldPath, status: known?.status ?? (exists ? .modified : .deleted), isConflicted: true)
        }
        return byPath.values.sorted { $0.path < $1.path }
    }

    static func splitFields(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
    }

    static func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// They would point git at another repository.
    static let repositoryVariables = ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_PREFIX", "GIT_NAMESPACE"]

    /// Set for every command that reads.
    private static let fixedVariables = ["GIT_OPTIONAL_LOCKS", "GIT_TERMINAL_PROMPT", "LC_ALL", "LANG"]

    private static func environment(adding extra: [String: String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in repositoryVariables { environment[key] = nil }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        environment.merge(extra) { _, new in new }
        return environment
    }

    static func process(_ arguments: [String], in directory: URL, environment extra: [String: String]) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = fixedOptions + arguments
        process.currentDirectoryURL = directory
        process.environment = environment(adding: extra)
        return process
    }

    private static func execute(_ arguments: [String], in directory: URL, allowedExitCodes: Set<Int32>,
                                        environment: [String: String] = [:], input: Data? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try executeBlocking(arguments, in: directory, allowedExitCodes: allowedExitCodes, environment: environment, input: input) })
            }
        }
    }

    private static func executeBlocking(_ arguments: [String], in directory: URL, allowedExitCodes: Set<Int32>,
                                             environment extra: [String: String], input: Data? = nil) throws -> Data {
        let process = process(arguments, in: directory, environment: extra)
        let output = Pipe.closedOnExec()
        let errors = Pipe.closedOnExec()
        process.standardOutput = output
        process.standardError = errors
        let inputPipe = input.map { _ in Pipe.closedOnExec() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw GitError(message: error.localizedDescription)
        }

        if let input, let inputPipe {
            // Written on its own thread: a large input would fill the pipe while git is already writing output.
            let writer = inputPipe.fileHandleForWriting
            // A git that exits early must not kill the app with SIGPIPE.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }

        // Both pipes are drained at once so a full buffer cannot stall git.
        nonisolated(unsafe) var errorData = Data()
        let group = DispatchGroup()
        group.enter()
        let errorHandle = errors.fileHandleForReading
        DispatchQueue.global().async {
            errorData = errorHandle.readDataToEndOfFile()
            group.leave()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        guard allowedExitCodes.contains(process.terminationStatus) else {
            throw GitError(status: process.terminationStatus, errors: errorData)
        }
        return data
    }
}
