import Foundation

/// What HEAD names.
public enum GitHead: Equatable, Sendable {
    case branch(String)
    /// The short commit.
    case detached(String)

    public var title: String {
        switch self {
        case .branch(let name), .detached(let name): name
        }
    }
}

public struct Branch: Equatable, Sendable {
    /// `main`, or `origin/main` for a remote one.
    public let name: String
    public let isRemote: Bool
    public let date: Date

    public init(name: String, isRemote: Bool, date: Date) {
        self.name = name
        self.isRemote = isRemote
        self.date = date
    }

    /// The full name; `name` alone can belong to a local and a remote branch.
    public var reference: String { (isRemote ? "refs/remotes/" : "refs/heads/") + name }

    /// Without the name of the remote.
    var localName: String {
        isRemote ? name.split(separator: "/", maxSplits: 1).last.map(String.init) ?? name : name
    }
}

/// What the user should know after a switch that worked.
public enum SwitchNotice: Equatable, Sendable {
    case hookFailed(String)
    case leftCommits(count: Int, commit: String)
}

extension GitClient {
    public func head() async throws -> GitHead {
        let name = Self.text(try await run(["symbolic-ref", "-q", "HEAD"], allowedExitCodes: [0, 1]))
        if !name.isEmpty { return .branch(name.hasPrefix("refs/heads/") ? String(name.dropFirst(11)) : name) }
        return .detached(Self.text(try await run(["rev-parse", "--short", "HEAD"])))
    }

    /// Local branches by latest commit, then remote ones without a local branch of the same name.
    public func branches() async throws -> [Branch] {
        let output = try await run(["for-each-ref", "--sort=-committerdate",
                                    "--format=%(refname)%00%(committerdate:unix)%00%(symref)", "refs/heads", "refs/remotes"])
        var local: [Branch] = [], remote: [Branch] = []
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            // A symbolic one, such as origin/HEAD, only repeats another branch.
            guard fields.count == 3, fields[2].isEmpty else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(fields[1]) ?? 0)
            for (prefix, isRemote) in [("refs/heads/", false), ("refs/remotes/", true)] where fields[0].hasPrefix(prefix) {
                let name = String(fields[0].dropFirst(prefix.count))
                // `git switch` would read it as an option.
                if name.hasPrefix("-") { continue }
                if isRemote { remote.append(Branch(name: name, isRemote: true, date: date)) }
                else { local.append(Branch(name: name, isRemote: false, date: date)) }
            }
        }
        let names = Set(local.map(\.name))
        return local + remote.filter { !names.contains($0.localName) }
    }

    /// The only command of the app that changes a repository; never with an option that discards work.
    /// `environment`: the login shell's, because hooks and filters such as Git LFS are found through its PATH.
    @discardableResult
    public func switchTo(_ branch: Branch, environment: [String: String]) async throws -> SwitchNotice? {
        // The full name: a local branch can be called `origin/main` too.
        let target = branch.isRemote ? ["--track", branch.reference] : ["--no-guess", branch.name]
        // By default git replaces ignored files, such as a local `.env`, without a word.
        let arguments = ["-c", "core.fsmonitor=false", "-c", "core.precomposeunicode=true", "switch", "--no-overwrite-ignore"] + target
        var environment = environment.filter { !Self.repositoryVariables.contains($0.key) }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let root = layout.root, scratch = scratchDirectory
        let complete = environment
        let before = try await head()
        let left = try await commitsOnNoBranch(before)
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try Self.runSwitch(arguments, in: root, environment: complete, scratch: scratch) })
                }
            }
            return left
        } catch let error as GitError {
            // Git reports a failing `post-checkout` hook as its own failure, although the branch was switched.
            guard let after = try? await head(), after != before, case .branch(let name) = after,
                  branch.isRemote || name == branch.name else { throw error }
            return left ?? .hookFailed(error.message)
        }
    }

    /// Commits that only a detached HEAD holds: after a switch nothing names them.
    private func commitsOnNoBranch(_ head: GitHead) async throws -> SwitchNotice? {
        guard case .detached(let commit) = head else { return nil }
        let output = try await run(["rev-list", "--count", "HEAD", "--not", "--branches", "--tags", "--remotes"])
        let count = Int(Self.text(output)) ?? 0
        return count > 0 ? .leftCommits(count: count, commit: commit) : nil
    }

    /// Errors go to a file: a program that a hook leaves running would hold a pipe open.
    private static func runSwitch(_ arguments: [String], in root: URL, environment: [String: String], scratch: URL) throws {
        let file = scratch.appendingPathComponent("vibediff-switch-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw GitError(message: "Could not write to \(scratch.path).")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let errors = try FileHandle(forWritingTo: file)
        defer { try? errors.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw GitError(message: error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitError(status: process.terminationStatus, errors: (try? Data(contentsOf: file)) ?? Data())
        }
    }
}
