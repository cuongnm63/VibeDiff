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
    /// A remote one whose name a local branch has too, at another commit. It can be merged, but not switched to.
    public let hasLocal: Bool
    /// Who wrote its latest commit.
    public let author: String

    public init(name: String, isRemote: Bool, date: Date, hasLocal: Bool = false, author: String = "") {
        self.author = author
        self.name = name
        self.isRemote = isRemote
        self.date = date
        self.hasLocal = hasLocal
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

    /// Local branches by latest commit, then remote ones, without those that are where the local branch of the same name is.
    public func branches() async throws -> [Branch] {
        let output = try await run(["for-each-ref", "--sort=-committerdate",
                                    "--format=%(refname)%00%(committerdate:unix)%00%(symref)%00%(objectname)%00%(authorname)", "refs/heads", "refs/remotes"])
        var local: [Branch] = [], remote: [(branch: Branch, commit: String)] = [], commits: [String: String] = [:]
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            // A symbolic one, such as origin/HEAD, only repeats another branch.
            guard fields.count == 5, fields[2].isEmpty else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(fields[1]) ?? 0)
            for (prefix, isRemote) in [("refs/heads/", false), ("refs/remotes/", true)] where fields[0].hasPrefix(prefix) {
                let name = String(fields[0].dropFirst(prefix.count))
                // `git switch` would read it as an option.
                if name.hasPrefix("-") { continue }
                let branch = Branch(name: name, isRemote: isRemote, date: date, author: fields[4])
                if isRemote {
                    remote.append((branch, fields[3]))
                } else {
                    local.append(branch)
                    commits[name] = fields[3]
                }
            }
        }
        return local + remote.compactMap { branch, commit in
            guard let ours = commits[branch.localName] else { return branch }
            return ours == commit ? nil : Branch(name: branch.name, isRemote: true, date: branch.date, hasLocal: true, author: branch.author)
        }
    }

    /// Never with an option that discards work. `environment`: see `change`.
    @discardableResult
    public func switchTo(_ branch: Branch, environment: [String: String]) async throws -> SwitchNotice? {
        // The full name: a local branch can be called `origin/main` too.
        try await moveHead(branch.isRemote ? ["--track", branch.reference] : ["--no-guess", branch.name], environment: environment) {
            if case .branch(let name) = $0 { branch.isRemote || name == branch.name } else { false }
        }
    }

    /// Runs `git switch`; `arrived` tells whether HEAD is where it should go.
    func moveHead(_ target: [String], environment: [String: String], arrived: (GitHead) -> Bool) async throws -> SwitchNotice? {
        // By default git replaces ignored files, such as a local `.env`, without a word.
        let before = try await head()
        let left = try await commitsOnNoBranch(before)
        do {
            try await change(["switch", "--no-overwrite-ignore"] + target, environment: environment, reportsOutput: false)
            return left
        } catch let error as GitError {
            // Git reports a failing `post-checkout` hook as its own failure, although the branch was switched.
            guard let after = try? await head(), after != before, arrived(after) else { throw error }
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
}
