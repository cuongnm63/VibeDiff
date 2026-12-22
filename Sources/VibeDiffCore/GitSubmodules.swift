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

/// The branch that a pull goes into, and where from.
public struct PullSource: Equatable, Sendable {
    /// nil in a submodule at a commit: a pull only moves it forward then.
    public let branch: String?
    public let upstream: Branch
    /// nil when the branch follows one of this repository.
    public let remote: String?

    /// Without the name of the remote.
    public var name: String { remote.map { String(upstream.name.dropFirst($0.count + 1)) } ?? upstream.name }
}

/// Everything the current branch can be pulled from, as far as the last fetch knows.
public struct PullChoices: Sendable {
    public let branch: String?
    /// The one it follows, or that of the same name.
    public let usual: PullSource?
    /// The usual one first; nil is this repository, only there when the branch follows a branch of it.
    public let remotes: [String?]
    /// The latest first.
    public let sources: [PullSource]
}

/// What `git pull` can be told, by its names.
public enum PullOption: String, CaseIterable, Sendable {
    case rebase = "--rebase", onlyForward = "--ff-only", alwaysMerge = "--no-ff", squash = "--squash", noCommit = "--no-commit"

    /// Git refuses some of them together, and a rebase makes no use of the others.
    public func goes(with other: PullOption) -> Bool {
        if self == other { return true }
        let pair: Set = [self, other]
        return !pair.contains(.rebase) && pair != [.onlyForward, .alwaysMerge] && pair != [.alwaysMerge, .squash] && pair != [.squash, .noCommit]
    }
}

/// What a pull would do, after the remote was asked.
public struct PullPlan: Equatable, Sendable {
    public let branch: String?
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

    func recordedSubmodules() async throws -> [(path: String, commit: String)] {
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

    /// What the current branch pulls from, as far as the last fetch knows.
    public func pullSource() async throws -> PullSource {
        try await requireReady(on: nil)
        guard case .branch(let name) = try await head() else {
            if let followed = try await followedByOuter() { return followed }
            throw GitError(message: "No branch is checked out, so there is nothing to pull into. Choose a branch first.")
        }
        let fields = Self.text(try await run(["for-each-ref", "--format=%(upstream)%00%(upstream:remotename)", "refs/heads/" + name])).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var upstream = fields.first ?? "", remote = fields.count > 1 ? fields[1] : ""
        if upstream.isEmpty {
            let remotes = try await remotes()
            guard let first = remotes.first(where: { $0 == "origin" }) ?? remotes.first else { throw Self.noRemote }
            (upstream, remote) = ("refs/remotes/\(first)/\(name)", first)
        }
        let isRemote = upstream.hasPrefix("refs/remotes/")
        // "." is this repository: the branch follows another local one.
        return PullSource(branch: name, upstream: Branch(name: String(upstream.dropFirst(isRemote ? 13 : 11)), isRemote: isRemote, date: .now), remote: remote.isEmpty || remote == "." ? nil : remote)
    }

    /// For a submodule at a commit, what `git submodule update --remote` would take: the branch named in .gitmodules, or the remote's default one.
    private func followedByOuter() async throws -> PullSource? {
        let found = Self.text(try await run(["rev-parse", "--show-superproject-working-tree"]))
        guard !found.isEmpty else { return nil }
        let outer = Self.realPath(found), remotes = try await remotes()
        guard let remote = remotes.first(where: { $0 == "origin" }) ?? remotes.first else { throw Self.noRemote }
        let settings = Self.splitFields(try await run(["config", "--file", outer + "/.gitmodules", "-z", "--get-regexp", #"^submodule\..*\.(path|branch)$"#], allowedExitCodes: [0, 1]))
            .compactMap { entry in entry.firstIndex(of: "\n").map { (key: String(entry[..<$0]), value: String(entry[entry.index(after: $0)...])) } }
        let own = settings.first { $0.key.hasSuffix(".path") && outer + "/" + $0.value == layout.root.path }?.key.dropLast(5)
        var name = own.flatMap { own in settings.first { $0.key == own + ".branch" }?.value }
        if name == "." {
            guard case .branch(let same) = try await GitClient.open(URL(fileURLWithPath: outer)).head() else { return nil }
            name = same
        }
        let prefix = "refs/remotes/\(remote)/"
        if name == nil {
            let main = Self.text(try await run(["symbolic-ref", "--quiet", prefix + "HEAD"], allowedExitCodes: [0, 1]))
            if main.hasPrefix(prefix) { name = String(main.dropFirst(prefix.count)) }
        }
        guard let name else { throw GitError(message: "The remote names no default branch, so choose a branch for this submodule first.") }
        return PullSource(branch: nil, upstream: Branch(name: "\(remote)/\(name)", isRemote: true, date: .now), remote: remote)
    }

    /// For a repository at a commit, which stays without a branch. Never leaves a commit behind.
    public func moveForward(to branch: Branch, environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        try await git.requireReady(on: nil)
        guard case .detached = try await git.head() else { throw GitError(message: "A branch was chosen in the meantime. Nothing was changed.") }
        guard try await git.isAncestor("HEAD", of: branch.reference) else {
            if try await git.isAncestor(branch.reference, of: "HEAD") { return .upToDate }
            throw GitError(message: "It has commits that are not in \(branch.name). Choose a branch for them first.")
        }
        return try await git.merge(branch, options: [.onlyForward], environment: environment)
    }

    /// What each submodule that is here lacks of what it would pull, by path, as far as the last fetch knows; without those that lack nothing.
    public func newInSubmodules(_ submodules: [Submodule]) async -> [String: Int] {
        var found: [String: Int] = [:]
        for submodule in submodules where submodule.head != nil {
            guard let client = try? await repository(submodule.path), let source = try? await client.pullSource(), let behind = try? await client.counts(source)?.behind, behind > 0 else { continue }
            found[submodule.path] = behind
        }
        return found
    }

    public func pullChoices() async throws -> PullChoices {
        let usual = try await pullSource(), names = try await remotes()
        var remotes: [String?] = names
        if let place = remotes.firstIndex(of: usual.remote) { remotes.remove(at: place) }
        remotes.insert(usual.remote, at: 0)
        var sources: [PullSource] = []
        let output = try await run(["for-each-ref", "--sort=-committerdate", "--format=%(refname)%00%(committerdate:unix)%00%(symref)", "refs/remotes"] + (usual.remote == nil ? ["refs/heads"] : []))
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, fields[2].isEmpty else { continue }
            let isRemote = fields[0].hasPrefix("refs/remotes/"), name = String(fields[0].dropFirst(isRemote ? 13 : 11))
            let remote = isRemote ? names.filter { name.hasPrefix($0 + "/") }.max { $0.count < $1.count } : nil
            guard isRemote ? remote != nil : name != usual.branch else { continue }
            sources.append(PullSource(branch: usual.branch, upstream: Branch(name: name, isRemote: isRemote, date: Date(timeIntervalSince1970: TimeInterval(fields[1]) ?? 0)), remote: remote))
        }
        return PullChoices(branch: usual.branch, usual: sources.first { $0.upstream.reference == usual.upstream.reference }, remotes: remotes, sources: sources)
    }

    public func fetch(_ remote: String, environment: [String: String], stopper: GitStopper? = nil) async throws {
        try await change(["fetch", remote], environment: environment, stopper: stopper)
    }

    /// nil when the other branch is not known here.
    public func counts(_ source: PullSource) async throws -> (ahead: Int, behind: Int)? {
        guard !Self.text(try await run(["rev-parse", "--verify", "--quiet", source.upstream.reference], allowedExitCodes: [0, 1])).isEmpty else { return nil }
        let counts = Self.text(try await run(["rev-list", "--left-right", "--count", "HEAD...\(source.upstream.reference)", "--"])).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { throw GitError(message: "Unexpected output from git rev-list") }
        return (counts[0], counts[1])
    }

    /// Fetches, and tells what is new for the current branch. `chosen`: from there instead, which was fetched already.
    public func pullPlan(from chosen: PullSource? = nil, environment: [String: String], stopper: GitStopper? = nil) async throws -> PullPlan {
        let git = reading(with: environment)
        if let chosen {
            try await git.requireReady(on: chosen.branch)
            if chosen.branch == nil, case .branch = try await git.head() { throw GitError(message: "A branch was chosen in the meantime. Nothing was changed.") }
        }
        let source = if let chosen { chosen } else { try await git.pullSource() }, name = source.branch
        if chosen == nil, let remote = source.remote { try await fetch(remote, environment: environment, stopper: stopper) }
        guard let counts = try await git.counts(source) else {
            throw GitError(message: "\u{201C}\(name ?? source.upstream.name)\u{201D} is not on \(source.remote ?? "the remote"). Push it first.")
        }
        var setting = ""
        if let name { setting = Self.text(try await git.run(["config", "--get", "branch.\(name).rebase"], allowedExitCodes: [0, 1])) }
        if setting.isEmpty { setting = Self.text(try await git.run(["config", "--get", "pull.rebase"], allowedExitCodes: [0, 1])) }
        return PullPlan(branch: name, upstream: source.upstream, ahead: counts.ahead, behind: counts.behind, prefersRebase: !["", "false", "no", "off", "0"].contains(setting.lowercased()))
    }

    /// How many commits each local branch lacks of the one it follows, by reference, as far as the last fetch knows; without those that lack none.
    public func newCounts(onlyOf name: String? = nil) async throws -> [String: Int] {
        var found: [String: Int] = [:], followsNone: Set<String> = []
        let output = try await run(["for-each-ref", "--format=%(refname)%00%(upstream)%00%(upstream:track,nobracket)", "refs/heads" + (name.map { "/" + $0 } ?? "")])
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 else { continue }
            if fields[1].isEmpty { followsNone.insert(fields[0]) }
            // "ahead 1, behind 2"
            if let count = fields[2].components(separatedBy: "behind ").dropFirst().first.flatMap({ Int($0) }) { found[fields[0]] = count }
        }
        // A pull takes the branch of the same name then.
        if case .branch(let current)? = try? await head(), followsNone.contains("refs/heads/" + current),
           let source = try? await pullSource(), let behind = try await counts(source)?.behind, behind > 0 { found["refs/heads/" + current] = behind }
        return found
    }

    /// Fetches what the current branch follows, without asking for a login and without the traces of a fetch that was asked for.
    func fetchQuietly(_ remote: String, environment: [String: String], stopper: GitStopper) async throws {
        var environment = environment
        for (name, value) in ["GIT_ASKPASS": "/usr/bin/true", "SSH_ASKPASS_REQUIRE": "never", "GCM_INTERACTIVE": "never"] { environment[name] = value }
        try await change(["fetch", "--quiet", "--no-write-fetch-head", "--no-auto-maintenance", "--no-recurse-submodules", remote], environment: environment, stopper: stopper)
    }

    /// Submodules on a branch get what is new on it, as long as they have no commits of their own; the others go to the commit that is named here.
    public func pullSubmodules(environment: [String: String], stopper: GitStopper? = nil) async throws -> [String] {
        var problems = try await updateSubmodules(downloads: true, environment: environment, stopper: stopper)
        for submodule in try await submodules() where submodule.isOnBranch {
            do {
                let client = try await repository(submodule.path), plan = try await client.pullPlan(environment: environment, stopper: stopper)
                if plan.behind > 0, plan.ahead > 0 {
                    problems.append("\(submodule.path): \(plan.branch ?? "HEAD") and \(plan.upstream.name) both have commits of their own. Pull it by itself to merge or rebase.")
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
