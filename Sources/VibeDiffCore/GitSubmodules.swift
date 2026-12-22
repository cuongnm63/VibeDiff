import Foundation

/// A repository inside another one, at the commit that the outer one names.
public struct Submodule: Equatable, Sendable {
    /// In the outermost repository.
    public let path: String
    public let recorded: String
    /// nil when it was never downloaded.
    public let head: GitHead?
    public let commit: String?

    public var isAtRecorded: Bool { commit == recorded }
    public var isOnBranch: Bool { if case .branch? = head { true } else { false } }
}

/// What a pull would do, after the remote was asked.
public struct PullPlan: Equatable, Sendable {
    public let branch: String
    public let upstream: Branch
    public let ahead: Int
    public let behind: Int
    /// What git is set up to do when both have commits of their own.
    public let prefersRebase: Bool
}

extension GitClient {
    public var hasSubmodules: Bool { FileManager.default.fileExists(atPath: layout.root.appendingPathComponent(".gitmodules").path) }

    /// This one, or the submodule at a path.
    public func repository(_ submodule: String?) async throws -> GitClient {
        guard let submodule else { return self }
        let folder = layout.root.appendingPathComponent(submodule)
        // In an empty folder git would find the repository around it.
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) else {
            throw GitError(message: "\u{201C}\(submodule)\u{201D} is not downloaded yet. Choose Update Submodules first.")
        }
        var client = try await GitClient.open(folder)
        client.scratchDirectory = scratchDirectory
        return client
    }

    /// Also those in submodules, each behind the one it is in.
    public func submodules() async throws -> [Submodule] {
        guard hasSubmodules else { return [] }
        var found: [Submodule] = []
        for (path, recorded) in try await recordedSubmodules() {
            guard let client = try? await repository(path) else {
                found.append(Submodule(path: path, recorded: recorded, head: nil, commit: nil))
                continue
            }
            found.append(Submodule(path: path, recorded: recorded, head: try? await client.head(), commit: try? await client.headCommit()))
            found += (try? await client.submodules())?.map { Submodule(path: path + "/" + $0.path, recorded: $0.recorded, head: $0.head, commit: $0.commit) } ?? []
        }
        return found
    }

    private func recordedSubmodules() async throws -> [(path: String, commit: String)] {
        Self.splitFields(try await run(["ls-files", "--stage", "-z"])).compactMap { entry in
            // "160000 commit stage<TAB>path"
            guard entry.hasPrefix("160000 "), let tab = entry.firstIndex(of: "\t") else { return nil }
            let fields = entry[..<tab].split(separator: " ")
            return fields.count == 3 && fields[2] == "0" ? (String(entry[entry.index(after: tab)...]), String(fields[1])) : nil
        }
    }

    /// Brings every submodule to the commit that this one names. One that is on a branch is being worked in and stays there.
    /// `downloads`: also those that are not here yet. Returns why some could not follow; git never replaces changes in them.
    @discardableResult
    public func updateSubmodules(downloads: Bool, environment: [String: String], stopper: GitStopper? = nil) async throws -> [String] {
        guard hasSubmodules else { return [] }
        var problems: [String] = []
        for (path, recorded) in try await recordedSubmodules() {
            let known = try? await repository(path)
            if known == nil, !downloads { continue }
            var isOnBranch = false
            if let known, case .branch? = try? await known.head() { isOnBranch = true }
            let commit = try? await known?.headCommit()
            do {
                if !isOnBranch, known == nil || commit != recorded {
                    try await change(["submodule", "update"] + (downloads ? ["--init"] : []) + ["--", path], environment: environment, stopper: stopper)
                }
                problems += try await repository(path).updateSubmodules(downloads: downloads, environment: environment, stopper: stopper).map { "\(path)/\($0)" }
            } catch let error as GitError {
                problems.append("\(path): \(error.message)")
            }
        }
        return problems
    }

    /// Switches every submodule that has a branch of this name to it. Returns the paths of the others.
    public func switchSubmodules(to name: String, environment: [String: String]) async throws -> (switched: [String], others: [String], problems: [String]) {
        var result: (switched: [String], others: [String], problems: [String]) = ([], [], [])
        for submodule in try await submodules() where submodule.head != nil {
            if submodule.head == .branch(name) { result.switched.append(submodule.path); continue }
            do {
                let client = try await repository(submodule.path)
                let branches = try await client.branches()
                guard let branch = branches.first(where: { !$0.isRemote && $0.name == name }) ?? branches.first(where: { $0.isRemote && $0.localName == name }) else {
                    result.others.append(submodule.path)
                    continue
                }
                try await client.switchTo(branch, environment: environment)
                result.switched.append(submodule.path)
            } catch let error as GitError {
                result.problems.append("\(submodule.path): \(error.message)")
            }
        }
        return result
    }

    // MARK: Pull

    /// Fetches, and tells what is new for the current branch.
    public func pullPlan(environment: [String: String], stopper: GitStopper? = nil) async throws -> PullPlan {
        let git = reading(with: environment)
        try await git.requireReady(on: nil)
        guard case .branch(let name) = try await git.head() else { throw GitError(message: "No branch is checked out, so there is nothing to pull into. Choose a branch first.") }
        let fields = Self.text(try await git.run(["for-each-ref", "--format=%(upstream)%00%(upstream:remotename)", "refs/heads/" + name])).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var upstream = fields.first ?? "", remote = fields.count > 1 ? fields[1] : ""
        if upstream.isEmpty {
            let remotes = try await git.remotes()
            guard let first = remotes.first(where: { $0 == "origin" }) ?? remotes.first else { throw Self.noRemote }
            (upstream, remote) = ("refs/remotes/\(first)/\(name)", first)
        }
        // "." is this repository: the branch follows another local one.
        if !remote.isEmpty, remote != "." { try await change(["fetch", remote], environment: environment, stopper: stopper) }
        guard !Self.text(try await git.run(["rev-parse", "--verify", "--quiet", upstream], allowedExitCodes: [0, 1])).isEmpty else {
            throw GitError(message: "\u{201C}\(name)\u{201D} is not on \(remote.isEmpty ? "the remote" : remote). Push it first.")
        }
        let counts = Self.text(try await git.run(["rev-list", "--left-right", "--count", "HEAD...\(upstream)", "--"])).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { throw GitError(message: "Unexpected output from git rev-list") }
        var setting = Self.text(try await git.run(["config", "--get", "branch.\(name).rebase"], allowedExitCodes: [0, 1]))
        if setting.isEmpty { setting = Self.text(try await git.run(["config", "--get", "pull.rebase"], allowedExitCodes: [0, 1])) }
        let isRemote = upstream.hasPrefix("refs/remotes/")
        return PullPlan(branch: name, upstream: Branch(name: String(upstream.dropFirst(isRemote ? 13 : 11)), isRemote: isRemote, date: .now),
                        ahead: counts[0], behind: counts[1], prefersRebase: !["", "false", "no", "off", "0"].contains(setting.lowercased()))
    }

    /// Submodules on a branch get what is new on it, as long as they have no commits of their own; the others go to the commit that is named here.
    public func pullSubmodules(environment: [String: String], stopper: GitStopper? = nil) async throws -> [String] {
        var problems = try await updateSubmodules(downloads: true, environment: environment, stopper: stopper)
        for submodule in try await submodules() where submodule.isOnBranch {
            do {
                let client = try await repository(submodule.path), plan = try await client.pullPlan(environment: environment, stopper: stopper)
                if plan.behind > 0, plan.ahead > 0 {
                    problems.append("\(submodule.path): \(plan.branch) and \(plan.upstream.name) both have commits of their own. Pull it by itself to merge or rebase.")
                } else if plan.behind > 0 {
                    _ = try await client.merge(plan.upstream, into: plan.branch, environment: environment)
                }
            } catch let error as GitError {
                problems.append("\(submodule.path): \(error.message)")
            }
        }
        return problems
    }
}
