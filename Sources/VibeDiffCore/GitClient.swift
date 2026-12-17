import Foundation

public struct GitError: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

public struct ChangedFile: Hashable, Sendable {
    public enum Status: Sendable { case modified, added, deleted, renamed }

    public let path: String
    public let oldPath: String?
    public let status: Status

    public init(path: String, oldPath: String? = nil, status: Status) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
    }
}

public struct GitClient: Sendable {
    public let layout: RepoLayout
    var scratchDirectory = FileManager.default.temporaryDirectory

    private static let executable = URL(fileURLWithPath: "/usr/bin/git")
    // An fsmonitor daemon would be started by read-only commands.
    private static let fixedOptions = ["-c", "core.fsmonitor=false"]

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
        try await run(arguments, allowedExitCodes: allowedExitCodes, environment: [:])
    }

    private func run(_ arguments: [String], allowedExitCodes: Set<Int32>, environment: [String: String]) async throws -> Data {
        try await Self.execute(arguments, in: layout.root, allowedExitCodes: allowedExitCodes, environment: environment)
    }

    public func headRevision() async throws -> String {
        let head = try await run(["rev-parse", "--verify", "-q", "HEAD"], allowedExitCodes: [0, 1])
        let text = Self.text(head)
        if !text.isEmpty { return text }
        return Self.text(try await run(["hash-object", "-t", "tree", "/dev/null"]))
    }

    public func changedFiles(since base: String) async throws -> [ChangedFile] {
        async let diff = runOnIndexCopy([
            "diff", "--name-status", "-z", "-M", "--no-relative",
            "--no-color", "--no-ext-diff", "--no-textconv", base, "--",
        ])
        // `ls-files --others` never refreshes or writes the index.
        async let untracked = run(["ls-files", "--others", "--exclude-standard", "-z"])
        return Self.merge(tracked: try await diff, untracked: try await untracked)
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
                guard copyfile(source.path, copy.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                environment["GIT_INDEX_FILE"] = copy.path
            } catch {
                throw GitError(message: "Could not copy the git index: \(error.localizedDescription)")
            }
        }
        return try await run(arguments, allowedExitCodes: allowedExitCodes, environment: environment)
    }

    private static func merge(tracked: Data, untracked: Data) -> [ChangedFile] {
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
            byPath[path] = ChangedFile(path: path, status: status)
        }
        return byPath.values.sorted { $0.path < $1.path }
    }

    private static func splitFields(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func environment(adding extra: [String: String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_PREFIX", "GIT_NAMESPACE"] {
            environment[key] = nil
        }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        environment.merge(extra) { _, new in new }
        return environment
    }

    private static func execute(_ arguments: [String], in directory: URL, allowedExitCodes: Set<Int32>,
                                        environment: [String: String] = [:]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try executeBlocking(arguments, in: directory, allowedExitCodes: allowedExitCodes, environment: environment) })
            }
        }
    }

    private static func executeBlocking(_ arguments: [String], in directory: URL, allowedExitCodes: Set<Int32>,
                                             environment extra: [String: String]) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = fixedOptions + arguments
        process.currentDirectoryURL = directory
        process.environment = environment(adding: extra)
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw GitError(message: error.localizedDescription)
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
            let message = text(errorData)
            throw GitError(message: message.isEmpty ? "git exited with status \(process.terminationStatus)" : message)
        }
        return data
    }
}
