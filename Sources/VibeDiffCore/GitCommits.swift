import Foundation

/// Changes that were put aside.
public struct Stash: Equatable, Sendable {
    public let commit: String
    public let message: String
    public let date: Date
    /// What it changed, compared with the commit it was made on.
    public let revision: FileRevision
}

public enum ResetMode: CaseIterable, Sendable {
    /// What the commits changed stays in the files, not committed.
    case keepingChanges
    /// The files go back too; git refuses if that would lose something that is not committed.
    case withFiles
}

/// A change to a commit that others are built on.
public enum CommitEdit: Equatable, Sendable {
    case drop
    case reword(String)
    /// Into the one before it, with this message for both.
    case squash(String)
}

/// Which version of a file in conflict to take.
public enum ConflictSide: Sendable { case ours, theirs }

extension GitClient {
    // MARK: Branches

    private func checkName(_ name: String, _ kind: String) async throws {
        guard !name.hasPrefix("-"), (try? await run(["check-ref-format", "refs/\(kind)/\(name)"])) != nil else {
            throw GitError(message: "\u{201C}\(name)\u{201D} cannot be the name of a \(kind == "tags" ? "tag" : "branch").")
        }
    }

    public func rename(_ branch: Branch, to name: String, environment: [String: String]) async throws {
        try await checkName(name, "heads")
        try await change(["branch", "-m", branch.name, name], environment: environment)
    }

    public func commit(of branch: Branch) async throws -> String { Self.text(try await run(["rev-parse", "--verify", branch.reference + "^{commit}"])) }

    /// The commits that no other branch and no tag holds: they are gone with the branch.
    public func commitsOnly(on branch: Branch) async throws -> (count: Int, subjects: [String]) {
        let others = Self.text(try await run(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"])).split(separator: "\n").map(String.init).filter { $0 != branch.reference }
        let input = ([branch.reference] + ["HEAD"].map { "^" + $0 } + others.map { "^" + $0 }).joined(separator: "\n") + "\n"
        let found = Self.text(try await run(["rev-list", "--stdin"], input: Data(input.utf8))).split(separator: "\n").map(String.init)
        return (found.count, try await subjects(of: found))
    }

    /// `commit`: where it was when the user was asked.
    public func delete(_ branch: Branch, at commit: String, environment: [String: String], stopper: GitStopper? = nil) async throws {
        guard try await self.commit(of: branch) == commit else { throw GitError(message: "\u{201C}\(branch.name)\u{201D} has other commits by now. Nothing was deleted.") }
        guard branch.isRemote else {
            try await change(["branch", "-D", branch.name], environment: environment)
            return
        }
        let remotes = try await remotes()
        guard let remote = remotes.filter({ branch.name.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { throw Self.noRemote }
        let name = String(branch.name.dropFirst(remote.count + 1)), reference = "refs/heads/" + name
        let main = Self.text(try await run(["symbolic-ref", "-q", "refs/remotes/\(remote)/HEAD"], allowedExitCodes: [0, 1]))
        guard !["main", "master"].contains(name.lowercased()), main != branch.reference else { throw GitError(message: "\u{201C}\(name)\u{201D} is the main branch of \(remote). VibeDiff never deletes it.") }
        try await change(["push", "--force-with-lease=\(reference):\(commit)", remote, ":" + reference], environment: environment, stopper: stopper)
    }

    // MARK: Commits

    private func requireHead(_ commit: String) async throws {
        try await requireReady(on: nil)
        guard try await headCommit() == commit else { throw GitError(message: "Another commit is the latest one by now. Nothing was changed.") }
    }

    /// Whether a remote had it at the last fetch: changing it then needs a force push.
    public func isPublished(_ commit: String) async throws -> Bool {
        !Self.text(try await run(["for-each-ref", "--count=1", "--contains", commit, "--format=%(refname)", "refs/remotes"])).isEmpty
    }

    /// Whether the current branch holds it.
    public func isInHead(_ commit: String) async throws -> Bool { try await isAncestor(commit, of: "HEAD") }

    /// Moves the current branch to another commit. `head`: where it was when the user was asked.
    public func reset(to commit: String, _ mode: ResetMode, from head: String, environment: [String: String]) async throws {
        let git = reading(with: environment)
        try await git.requireHead(head)
        if mode == .withFiles { try await git.refuseUntrackedFiles(at: try await git.filesAdded(by: commit)) }
        // `--keep` takes a file for changed when only its times are new.
        if mode == .withFiles { try await change(["update-index", "-q", "--refresh"], environment: environment) }
        try await change(["reset", mode == .withFiles ? "--keep" : "--soft", commit], environment: environment)
    }

    /// Copies a commit onto the current branch.
    public func cherryPick(_ commit: Commit, environment: [String: String]) async throws -> GitResult { try await take(commit, "cherry-pick", environment) }

    /// Undoes a commit with a new one.
    public func revertCommit(_ commit: Commit, environment: [String: String]) async throws -> GitResult { try await take(commit, "revert", environment) }

    private func take(_ commit: Commit, _ command: String, _ environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        try await git.requireReady(on: nil)
        guard commit.parents.count < 2 else { throw GitError(message: "\(commit.shortID) is a merge. Do this in the terminal, where you can say which side counts.") }
        let nothing = Self.text(try await git.run(["hash-object", "-t", "tree", "/dev/null"])), sides = [commit.parents.first ?? nothing, commit.id]
        let written = try await git.run(["diff-tree", "-r", "--raw", "--no-renames", "--diff-filter=A", "-z"] + (command == "revert" ? sides.reversed() : sides))
        let tracked = Set(Self.splitFields(try await git.run(["ls-files", "-z"])))
        try await git.refuseUntrackedFiles(at: Self.files(inRaw: written).filter { !tracked.contains($0) })
        do {
            return try await git.advance([command] + (command == "revert" ? ["--no-edit"] : []) + [commit.id], environment: environment)
        } catch let error as GitError {
            // Nothing is left of it: git waits for an answer that nobody would find.
            let left = try await git.unmergedFiles()
            if left.isEmpty, let waiting = operation(), [.cherryPicking, .reverting].contains(waiting) {
                try await change([command, "--abort"], environment: environment)
                return .upToDate
            }
            throw error
        }
    }

    /// Changes a commit of the current branch and builds the later ones again on top.
    public func edit(_ commit: Commit, _ edit: CommitEdit, from head: String, environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        try await git.requireHead(head)
        guard try await git.isInHead(commit.id) else { throw GitError(message: "\(commit.shortID) is not on the current branch.") }
        var base = commit.parents.first
        if case .squash = edit {
            guard let parent = base else { throw GitError(message: "There is no commit before it.") }
            base = Self.text(try await git.run(["rev-parse", "--verify", "--quiet", parent + "^"], allowedExitCodes: [0, 1, 128]))
            if base?.isEmpty == true { base = nil }
        }
        let range = (base.map { ["\($0)..HEAD"] } ?? ["HEAD"])
        guard Self.text(try await git.run(["rev-list", "--count", "--min-parents=2"] + range + ["--"])) == "0" else {
            throw GitError(message: "There are merges after this commit, which would be lost. Do this in the terminal with \u{201C}git rebase --rebase-merges\u{201D}.")
        }
        let passing = try await git.run(["log", "--format=", "--no-show-signature", "--raw", "--no-renames", "--diff-filter=d", "-z"] + range + ["--"])
        let tracked = Set(Self.splitFields(try await git.run(["ls-files", "-z"])))
        try await git.refuseUntrackedFiles(at: Self.files(inRaw: passing).filter { !tracked.contains($0) })
        var message = ""
        let todo = Self.text(try await git.run(["rev-list", "--reverse"] + range + ["--"])).split(separator: "\n").map { line -> String in
            guard line == commit.id else { return "pick \(line)" }
            switch edit {
            case .drop: return "drop \(line)"
            case .reword(let text): message = text; return "reword \(line)"
            case .squash(let text): message = text; return "squash \(line)"
            }
        }.joined(separator: "\n") + "\n"
        let files = ["todo", "message"].map { scratchDirectory.appendingPathComponent("vibediff-\($0)-\(UUID().uuidString)") }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        for (file, text) in zip(files, [todo, message]) { try Data(text.utf8).write(to: file) }
        // Git runs an editor through a shell, with the file to edit behind it.
        func copy(_ file: URL) -> String { "/bin/cp '\(file.path.replacing("'", with: "'\\''"))'" }
        return try await git.advance(["-c", "commit.cleanup=whitespace", "rebase", "-i", "--no-autostash", "--no-autosquash", "--no-fork-point"] + [base ?? "--root"],
                                     environment: environment, editors: (copy(files[0]), copy(files[1])))
    }

    // MARK: Tags

    public func createTag(_ name: String, at commit: String, environment: [String: String]) async throws {
        try await checkName(name, "tags")
        try await change(["tag", "--no-sign", name, commit], environment: environment)
    }

    public func deleteTag(_ name: String, environment: [String: String]) async throws { try await change(["tag", "-d", name], environment: environment) }

    public func pushTag(_ name: String, environment: [String: String], stopper: GitStopper? = nil) async throws -> String {
        let remotes = try await remotes()
        guard let remote = remotes.first(where: { $0 == "origin" }) ?? remotes.first else { throw Self.noRemote }
        try await change(["push", remote, "refs/tags/\(name):refs/tags/\(name)"], environment: environment, stopper: stopper)
        return remote
    }

    // MARK: Stashes

    public func stashes() async throws -> [Stash] {
        guard !Self.text(try await run(["rev-parse", "--verify", "--quiet", "refs/stash"], allowedExitCodes: [0, 1])).isEmpty else { return [] }
        return Self.splitFields(try await run(["log", "-z", "--walk-reflogs", "--no-color", "--no-show-signature", "--format=%H%x1f%P%x1f%at%x1f%gs", "refs/stash", "--"])).compactMap { entry in
            let fields = entry.split(separator: "\u{1F}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            return Stash(commit: fields[0], message: fields[3], date: Date(timeIntervalSince1970: TimeInterval(fields[2]) ?? 0),
                         revision: FileRevision(commit: fields[0], parent: fields[1].split(separator: " ").first.map(String.init)))
        }
    }

    /// Puts all changes aside; ignored files always stay. False when there was nothing.
    public func stash(_ message: String, withNewFiles: Bool, environment: [String: String]) async throws -> Bool {
        let git = reading(with: environment)
        try await git.requireReady(on: nil)
        let before = try await git.stashes().first?.commit
        try await change(["stash", "push"] + (withNewFiles ? ["--include-untracked"] : []) + (message.isEmpty ? [] : ["-m", message]), environment: environment)
        return try await git.stashes().first?.commit != before
    }

    /// Its place in the list, which moves with every new one.
    private func place(of stash: Stash) async throws -> String {
        guard let index = try await stashes().firstIndex(where: { $0.commit == stash.commit }) else { throw GitError(message: "This stash is gone by now.") }
        return "stash@{\(index)}"
    }

    /// `drops`: when it could be applied without a conflict.
    public func apply(_ stash: Stash, drops: Bool, environment: [String: String]) async throws -> GitResult {
        let git = reading(with: environment)
        try await git.requireReady(on: nil)
        let place = try await git.place(of: stash)
        try await git.refuseUntrackedFiles(at: try await git.filesAdded(by: stash.commit))
        do {
            try await change(["stash", drops ? "pop" : "apply", place], environment: environment)
            return .done
        } catch let error as GitError {
            let count = try await git.unmergedFiles().count
            guard count > 0 else { throw error }
            return .stopped(conflicts: count)
        }
    }

    public func drop(_ stash: Stash, environment: [String: String]) async throws { try await change(["stash", "drop", try await place(of: stash)], environment: environment) }

    // MARK: Conflicts

    /// Takes one version of a file as a whole. What was on disk goes to `discard` first.
    public func resolve(_ paths: [String], taking side: ConflictSide, environment: [String: String], discard: (URL) throws -> Void) async throws {
        for file in try await reading(with: environment).unmergedFiles() where paths.contains(file.path) {
            let url = layout.root.appendingPathComponent(file.path)
            if FileManager.default.fileExists(atPath: url.path) { try discard(url) }
            if file.objects[side == .ours ? 2 : 3] == nil {
                try await change(["--literal-pathspecs", "rm", "-q", "--cached", "--", file.path], environment: environment)
            } else {
                try await change(["--literal-pathspecs", "checkout", side == .ours ? "--ours" : "--theirs", "--", file.path], environment: environment)
                try await change(["add"], on: [file.path], environment: environment)
            }
        }
    }
}
