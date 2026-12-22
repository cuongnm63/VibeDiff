import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

/// Pull, submodules, branches, commits, stashes, tags and conflicts.
@Suite(.serialized) struct GitTasksTests {
    /// Git refuses submodules from a folder unless it is told so.
    private static let environment = [
        "PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_AUTHOR_NAME": "Test User", "GIT_AUTHOR_EMAIL": "test@example.com", "GIT_COMMITTER_NAME": "Test User", "GIT_COMMITTER_EMAIL": "test@example.com",
        "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "protocol.file.allow", "GIT_CONFIG_VALUE_0": "always",
    ]
    private var environment: [String: String] { Self.environment }

    private func git(_ repo: TemporaryRepo, _ arguments: String...) throws -> String {
        try TemporaryRepo.git(["-c", "protocol.file.allow=always"] + arguments, in: repo.root).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func text(_ repo: TemporaryRepo, _ path: String) -> String? { try? String(contentsOf: repo.url(path), encoding: .utf8) }
    private func subjects(_ repo: TemporaryRepo) throws -> [String] { try git(repo, "log", "--format=%s").split(separator: "\n").map(String.init) }

    /// One file for each commit.
    private func repo(_ commits: String...) throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        for name in commits { try repo.write("\(name).txt", "\(name)\n"); try repo.commitAll(name) }
        return repo
    }

    /// A repository, and one that was cloned from it.
    private func clone(of remote: TemporaryRepo) throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        try repo.write("own.txt", "x")
        try repo.commitAll("own")
        _ = try git(repo, "remote", "add", "origin", remote.root.path)
        _ = try git(repo, "fetch", "-q", "origin")
        _ = try git(repo, "switch", "-q", "-C", "main", "--track", "origin/main")
        return repo
    }

    // MARK: Pull

    @Test func pullsWhatIsNew() async throws {
        let remote = try repo("one"), repo = try clone(of: remote), client = try await GitClient.open(repo.root)
        #expect(try await client.pullPlan(environment: environment).behind == 0)
        try remote.write("two.txt", "two\n")
        try remote.commitAll("two")
        var plan = try await client.pullPlan(environment: environment)
        #expect(plan.branch == "main" && plan.upstream.name == "origin/main" && plan.upstream.isRemote && plan.ahead == 0 && plan.behind == 1 && !plan.prefersRebase)
        #expect(try await client.merge(plan.upstream, into: plan.branch, environment: environment) == .done)
        // Without a merge of its own.
        #expect(try subjects(repo) == ["two", "one"])

        try repo.write("mine.txt", "mine\n")
        try repo.commitAll("mine")
        try remote.write("three.txt", "three\n")
        try remote.commitAll("three")
        _ = try git(repo, "config", "pull.rebase", "true")
        plan = try await client.pullPlan(environment: environment)
        #expect(plan.ahead == 1 && plan.behind == 1 && plan.prefersRebase)
        #expect(try await client.rebase(onto: plan.upstream, current: "main", environment: environment) == .done)
        #expect(try subjects(repo) == ["mine", "three", "two", "one"])
    }

    @Test func countsWhatABranchLacks() async throws {
        let remote = try repo("one"), repo = try clone(of: remote), client = try await GitClient.open(repo.root)
        _ = try git(repo, "branch", "--track", "other", "origin/main")
        #expect(try await client.newCounts().isEmpty)
        for name in ["two", "three"] { try remote.write("\(name).txt", name); try remote.commitAll(name) }
        let trace = text(repo, ".git/FETCH_HEAD")
        try await client.fetchQuietly("origin", environment: environment, stopper: GitStopper())
        #expect(text(repo, ".git/FETCH_HEAD") == trace)
        #expect(try await client.newCounts() == ["refs/heads/main": 2, "refs/heads/other": 2])
        #expect(try await client.newCounts(onlyOf: "main") == ["refs/heads/main": 2])
        // Without a branch to follow, the one of the same name counts.
        _ = try git(repo, "branch", "--unset-upstream")
        #expect(try await client.newCounts(onlyOf: "main") == ["refs/heads/main": 2])
    }

    @Test func pullsFromAnotherBranch() async throws {
        let remote = try repo("one"), repo = try clone(of: remote), client = try await GitClient.open(repo.root)
        _ = try git(remote, "switch", "-q", "-c", "fix/price")
        try remote.write("two.txt", "two\n")
        try remote.commitAll("two")
        _ = try git(remote, "switch", "-q", "main")
        _ = try git(repo, "remote", "add", "copy", remote.root.path)
        try await client.fetch("origin", environment: environment)
        let choices = try await client.pullChoices()
        #expect(choices.branch == "main" && choices.usual?.name == "main" && choices.remotes == ["origin", "copy"])
        #expect(choices.sources.map(\.name).sorted() == ["fix/price", "main"] && choices.sources.allSatisfy { $0.remote == "origin" })
        let fix = try #require(choices.sources.first { $0.name == "fix/price" })
        #expect(try await client.counts(fix)?.behind == 1)
        let plan = try await client.pullPlan(from: fix, environment: environment)
        #expect(plan.branch == "main" && plan.upstream.name == "origin/fix/price" && plan.behind == 1)
        #expect(try await client.merge(plan.upstream, into: "main", options: [.squash], environment: environment) == .done)
        #expect(try subjects(repo) == ["one"] && text(repo, "two.txt") == "two\n")
        _ = try git(repo, "reset", "-q", "--hard")
        #expect(try await client.merge(plan.upstream, into: "main", options: [.alwaysMerge], environment: environment) == .done)
        #expect(try git(repo, "rev-parse", "HEAD^2") == git(remote, "rev-parse", "fix/price"))
        // A branch that nothing on the remote is named after has no usual one, but the others.
        _ = try git(repo, "switch", "-q", "--no-track", "-c", "new")
        let others = try await client.pullChoices()
        #expect(others.usual == nil && others.sources.count == 2)
        await #expect(throws: GitError.self) { try await client.pullPlan(from: fix, environment: environment) }
    }

    @Test func pullOptionsThatGitRefusesTogether() {
        #expect(!PullOption.rebase.goes(with: .squash) && !PullOption.onlyForward.goes(with: .alwaysMerge) && !PullOption.squash.goes(with: .noCommit))
        #expect(PullOption.noCommit.goes(with: .alwaysMerge) && PullOption.squash.goes(with: .onlyForward) && PullOption.rebase.goes(with: .rebase))
    }

    @Test func pullSaysWhatIsMissing() async throws {
        let alone = try repo("one"), client = try await GitClient.open(alone.root)
        await #expect(throws: GitError.self) { try await client.pullPlan(environment: environment) }
        let remote = try repo("one"), repo = try clone(of: remote), other = try await GitClient.open(repo.root)
        _ = try git(repo, "switch", "-q", "--no-track", "-c", "new")
        let error = await #expect(throws: GitError.self) { try await other.pullPlan(environment: environment) }
        #expect(error?.message.contains("Push it first") == true)
        _ = try git(repo, "switch", "-q", "--detach")
        await #expect(throws: GitError.self) { try await other.pullPlan(environment: environment) }
    }

    // MARK: Submodules

    /// `main` names the first commit of the submodule `lib`, `next` the second.
    private func withSubmodule() async throws -> (repo: TemporaryRepo, lib: TemporaryRepo, client: GitClient, commits: [String]) {
        let lib = try repo("lib-one"), repo = try repo("one"), first = try git(lib, "rev-parse", "HEAD")
        _ = try git(repo, "submodule", "-q", "add", lib.root.path, "lib")
        try repo.commitAll("with lib")
        try lib.write("lib-two.txt", "two\n")
        try lib.commitAll("lib-two")
        let second = try git(lib, "rev-parse", "HEAD")
        _ = try git(repo, "switch", "-q", "-c", "next")
        _ = try TemporaryRepo.git(["-c", "protocol.file.allow=always", "pull", "-q"], in: repo.url("lib"))
        try repo.commitAll("newer lib")
        _ = try git(repo, "switch", "-q", "main")
        _ = try TemporaryRepo.git(["switch", "-q", "--detach", first], in: repo.url("lib"))
        return (repo, lib, try await GitClient.open(repo.root), [first, second])
    }

    @Test func submodulesFollowTheBranch() async throws {
        let (repo, _, client, commits) = try await withSubmodule()
        var lib = try #require(try await client.submodules().first)
        #expect(lib.path == "lib" && lib.recorded == commits[0] && lib.commit == commits[0] && lib.isAtRecorded && !lib.isOnBranch)
        try await client.switchTo(Branch(name: "next", isRemote: false, date: .now), environment: environment)
        #expect(try await client.updateSubmodules(downloads: false, environment: environment).isEmpty)
        lib = try #require(try await client.submodules().first)
        #expect(lib.commit == commits[1] && lib.isAtRecorded && FileManager.default.fileExists(atPath: repo.url("lib/lib-two.txt").path))

        // What is not committed in it stays.
        try repo.write("lib/lib-two.txt", "changed\n")
        try await client.switchTo(Branch(name: "main", isRemote: false, date: .now), environment: environment)
        #expect(try await client.updateSubmodules(downloads: false, environment: environment).count == 1)
        #expect(text(repo, "lib/lib-two.txt") == "changed\n")
    }

    @Test func aSubmoduleOnABranchStaysThere() async throws {
        let fixture = try await withSubmodule(), (client, commits) = (fixture.client, fixture.commits), lib = try await client.repository("lib")
        // Its folders go away with it.
        defer { withExtendedLifetime(fixture) {} }
        try await lib.createBranch("work", at: "HEAD", environment: environment)
        try await client.switchTo(Branch(name: "next", isRemote: false, date: .now), environment: environment)
        #expect(try await client.updateSubmodules(downloads: true, environment: environment).isEmpty)
        #expect(try await lib.head() == .branch("work"))
        #expect(try await lib.headCommit() == commits[0])
        // Unless it is asked to go to the branch of the same name.
        _ = try await lib.createBranch("next", at: commits[1], environment: environment)
        try await lib.switchTo(Branch(name: "work", isRemote: false, date: .now), environment: environment)
        let result = try await client.switchSubmodules(to: "next", environment: environment)
        #expect(result.switched == ["lib"] && result.others.isEmpty && result.problems.isEmpty)
        #expect(try await lib.head() == .branch("next"))
        #expect(try await client.switchSubmodules(to: "nowhere", environment: environment).others == ["lib"])
    }

    @Test func listsTheFilesOfSubmodules() async throws {
        let (repo, _, client, _) = try await withSubmodule()
        try repo.write("lib/new.txt", "new\n")
        try repo.remove("lib/lib-one.txt")
        let tree = try await client.fileTree()
        #expect(tree.entries(in: "") == [.init(name: "lib", isFolder: true), .init(name: ".gitmodules", isFolder: false), .init(name: "one.txt", isFolder: false)])
        #expect(tree.entries(in: "lib") == [.init(name: "new.txt", isFolder: false)])
    }

    @Test func pullsASubmoduleThatIsOnNoBranch() async throws {
        let (repo, lib, client, commits) = try await withSubmodule(), inner = try await client.repository("lib")
        #expect(try await client.newInSubmodules(client.submodules()) == ["lib": 1])
        var plan = try await inner.pullPlan(environment: environment)
        #expect(plan.branch == nil && plan.upstream.name == "origin/main" && plan.behind == 1 && plan.ahead == 0)
        let choices = try await inner.pullChoices()
        #expect(choices.branch == nil && choices.usual?.name == "main")
        #expect(try await inner.moveForward(to: plan.upstream, environment: environment) == .done)
        #expect(try await inner.headCommit() == commits[1])
        guard case .detached = try await inner.head() else { Issue.record("on a branch"); return }

        // The branch that .gitmodules names comes before the default one.
        _ = try git(lib, "branch", "stable", commits[0])
        _ = try git(repo, "config", "--file", ".gitmodules", "submodule.lib.branch", "stable")
        plan = try await inner.pullPlan(environment: environment)
        #expect(plan.upstream.name == "origin/stable" && plan.behind == 0)

        // A commit of its own would be lost.
        try repo.write("lib/own.txt", "own\n")
        _ = try TemporaryRepo.git(["add", "."], in: repo.url("lib"))
        _ = try TemporaryRepo.git(["-c", "user.name=Test User", "-c", "user.email=test@example.com", "commit", "-q", "-m", "own"], in: repo.url("lib"))
        try lib.write("lib-three.txt", "three\n")
        try lib.commitAll("lib-three")
        try await inner.fetch("origin", environment: environment)
        await #expect(throws: GitError.self) { try await inner.moveForward(to: Branch(name: "origin/main", isRemote: true, date: .now), environment: environment) }
        #expect(text(repo, "lib/own.txt") == "own\n")
    }

    @Test func pullsAndDownloadsSubmodules() async throws {
        let (repo, lib, client, commits) = try await withSubmodule()
        // On a branch it gets what is new there.
        _ = try TemporaryRepo.git(["switch", "-q", "main"], in: repo.url("lib"))
        _ = try TemporaryRepo.git(["reset", "-q", "--hard", commits[0]], in: repo.url("lib"))
        try lib.write("lib-three.txt", "three\n")
        try lib.commitAll("lib-three")
        #expect(try await client.pullSubmodules(environment: environment).isEmpty)
        #expect(text(repo, "lib/lib-three.txt") == "three\n")

        let copy = try clone(of: repo), other = try await GitClient.open(copy.root)
        #expect(try await other.submodules().map(\.head) == [nil])
        await #expect(throws: GitError.self) { try await other.repository("lib") }
        #expect(try await other.updateSubmodules(downloads: false, environment: environment).isEmpty)
        #expect(try await other.submodules().map(\.head) == [nil])
        #expect(try await other.updateSubmodules(downloads: true, environment: environment).isEmpty)
        #expect(try await other.submodules().first?.commit == commits[0] && text(copy, "lib/lib-one.txt") == "lib-one\n")
    }

    // MARK: Branches

    @Test func renamesAndDeletesBranches() async throws {
        let remote = try repo("one"), repo = try clone(of: remote), client = try await GitClient.open(repo.root)
        func branch(_ name: String) -> Branch { Branch(name: name, isRemote: false, date: .now) }
        try await client.createBranch("old", at: "refs/remotes/origin/main", environment: environment)
        #expect(try git(repo, "for-each-ref", "--format=%(upstream)", "refs/heads/old").isEmpty)
        try repo.write("two.txt", "two\n")
        try repo.commitAll("two")
        try await client.rename(branch("old"), to: "new", environment: environment)
        await #expect(throws: GitError.self) { try await client.rename(branch("new"), to: "-x y", environment: environment) }
        try await client.switchTo(branch("main"), environment: environment)
        let lost = try await client.commitsOnly(on: branch("new")), tip = try await client.commit(of: branch("new"))
        #expect(lost.count == 1 && lost.subjects.first?.hasSuffix(" two") == true)
        await #expect(throws: GitError.self) { try await client.delete(branch("new"), at: "other", environment: environment) }
        try await client.delete(branch("new"), at: tip, environment: environment)
        #expect(try await client.branches().map(\.name) == ["main"])

        _ = try git(remote, "branch", "gone")
        _ = try git(repo, "fetch", "-q", "origin")
        let there = Branch(name: "origin/gone", isRemote: true, date: .now), main = Branch(name: "origin/main", isRemote: true, date: .now)
        try await client.delete(there, at: try await client.commit(of: there), environment: environment)
        #expect(try git(remote, "branch", "--format=%(refname:short)") == "main")
        let commit = try await client.commit(of: main)
        await #expect(throws: GitError.self) { try await client.delete(main, at: commit, environment: environment) }
    }

    // MARK: Commits

    private func commit(_ client: GitClient, _ subject: String) async throws -> Commit { try #require(try await client.history(.all).first { $0.subject == subject }) }
    private func head(_ client: GitClient) async throws -> String { try #require(try await client.headCommit()) }

    @Test func amendsAndUndoes() async throws {
        let repo = try repo("one", "two"), client = try await GitClient.open(repo.root)
        try repo.write("two.txt", "better\n")
        try await client.commit([ChangedFile(path: "two.txt", status: .modified)], message: "two, better", amends: true, environment: environment)
        #expect(try subjects(repo) == ["two, better", "one"] && git(repo, "show", "HEAD:two.txt") == "better")
        try repo.write("one.txt", "not in it\n")
        try await client.commit([], message: "only the words", amends: true, environment: environment)
        #expect(try subjects(repo) == ["only the words", "one"] && git(repo, "show", "HEAD:one.txt") == "one")
        try await client.reset(to: try await commit(client, "one").id, .keepingChanges, from: try await head(client), environment: environment)
        #expect(try subjects(repo) == ["one"] && text(repo, "two.txt") == "better\n" && text(repo, "one.txt") == "not in it\n")
    }

    @Test func aResetLosesNothing() async throws {
        let repo = try repo("one", "two"), client = try await GitClient.open(repo.root), first = try await commit(client, "one").id, tip = try await head(client)
        try repo.write("two.txt", "not committed\n")
        await #expect(throws: GitError.self) { try await client.reset(to: first, .withFiles, from: tip, environment: environment) }
        #expect(text(repo, "two.txt") == "not committed\n")
        await #expect(throws: GitError.self) { try await client.reset(to: first, .keepingChanges, from: first, environment: environment) }
        try repo.write("two.txt", "two\n")
        try await client.reset(to: first, .withFiles, from: tip, environment: environment)
        #expect(text(repo, "two.txt") == nil)
    }

    @Test func cherryPicksAndReverts() async throws {
        let repo = try repo("one"), client = try await GitClient.open(repo.root)
        _ = try git(repo, "switch", "-q", "-c", "other")
        try repo.write("two.txt", "two\n")
        try repo.commitAll("two")
        _ = try git(repo, "switch", "-q", "main")
        let two = try await commit(client, "two")
        #expect(try await client.cherryPick(two, environment: environment) == .done && text(repo, "two.txt") == "two\n")
        // A second time nothing is left of it, and nothing is left waiting.
        #expect(try await client.cherryPick(two, environment: environment) == .upToDate && client.operation() == nil)
        #expect(try await client.revertCommit(two, environment: environment) == .done && text(repo, "two.txt") == nil)
        #expect(try subjects(repo).first == "Revert \"two\"")
        // A file that git does not know is in the way.
        try repo.write("two.txt", "mine\n")
        try repo.write(".git/info/exclude", "two.txt\n")
        await #expect(throws: GitError.self) { try await client.cherryPick(two, environment: environment) }
        #expect(text(repo, "two.txt") == "mine\n")
    }

    @Test func aCherryPickCanConflict() async throws {
        let repo = try repo("one"), client = try await GitClient.open(repo.root)
        _ = try git(repo, "switch", "-q", "-c", "other")
        try repo.write("one.txt", "theirs\n")
        try repo.commitAll("theirs")
        _ = try git(repo, "switch", "-q", "main")
        try repo.write("one.txt", "ours\n")
        try repo.commitAll("ours")
        let theirs = try await commit(client, "theirs")
        #expect(try await client.cherryPick(theirs, environment: environment) == .stopped(conflicts: 1) && client.operation() == .cherryPicking)
        try await client.abortOperation(client.operationID(), environment: environment)
        #expect(client.operation() == nil && text(repo, "one.txt") == "ours\n")
        _ = try await client.cherryPick(theirs, environment: environment)
        var thrown: [String] = []
        try await client.resolve(["one.txt"], taking: .theirs, environment: environment) { thrown.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) }
        #expect(thrown == ["one.txt"] && text(repo, "one.txt") == "theirs\n")
        #expect(try await client.continueOperation(client.operationID(), environment: environment) == .done)
        #expect(try subjects(repo) == ["theirs", "ours", "one"])
    }

    @Test func editsEarlierCommits() async throws {
        let repo = try repo("one", "two", "three", "four"), client = try await GitClient.open(repo.root)
        #expect(try await client.edit(commit(client, "two"), .reword("zwei\n\n# 2 is part of it"), from: head(client), environment: environment) == .done)
        #expect(try subjects(repo) == ["four", "three", "zwei", "one"] && git(repo, "log", "-1", "--format=%b", "HEAD~2") == "# 2 is part of it")
        #expect(try await client.edit(commit(client, "three"), .squash("zwei and three"), from: head(client), environment: environment) == .done)
        #expect(try subjects(repo) == ["four", "zwei and three", "one"])
        #expect(try await client.edit(commit(client, "zwei and three"), .drop, from: head(client), environment: environment) == .done)
        #expect(try subjects(repo) == ["four", "one"] && text(repo, "two.txt") == nil && text(repo, "four.txt") == "four\n")
        #expect(try await client.edit(commit(client, "four"), .squash("all"), from: head(client), environment: environment) == .done)
        #expect(try subjects(repo) == ["all"] && text(repo, "one.txt") == "one\n")
        // Merges would be lost.
        _ = try git(repo, "switch", "-q", "-c", "side")
        try repo.write("side.txt", "s\n")
        try repo.commitAll("side")
        _ = try git(repo, "switch", "-q", "main")
        _ = try git(repo, "merge", "-q", "--no-ff", "--no-edit", "side")
        let tip = try await head(client), all = try await commit(client, "all")
        await #expect(throws: GitError.self) { try await client.edit(all, .reword("x"), from: tip, environment: environment) }
        #expect(try await head(client) == tip)
    }

    // MARK: Stashes and tags

    @Test func stashesChanges() async throws {
        let repo = try repo("one", "two"), client = try await GitClient.open(repo.root)
        #expect(try await client.stashes().isEmpty)
        #expect(try await client.stash("", withNewFiles: true, environment: environment) == false)
        try repo.write("one.txt", "changed\n")
        try repo.write("new.txt", "new\n")
        #expect(try await client.stash("first", withNewFiles: false, environment: environment))
        #expect(text(repo, "one.txt") == "one\n" && text(repo, "new.txt") == "new\n")
        #expect(try await client.stash("second", withNewFiles: true, environment: environment) && text(repo, "new.txt") == nil)
        let stashes = try await client.stashes()
        #expect(stashes.map(\.message) == ["On main: second", "On main: first"])
        #expect(try await client.files(of: stashes[1].revision).map(\.path) == ["one.txt"])
        // It is found by what it is, not by where it stood.
        try await client.drop(stashes[0], environment: environment)
        #expect(try await client.apply(stashes[1], drops: true, environment: environment) == .done)
        #expect(try await client.stashes().isEmpty && text(repo, "one.txt") == "changed\n")
        await #expect(throws: GitError.self) { try await client.apply(stashes[1], drops: false, environment: environment) }
    }

    @Test func aStashCanConflict() async throws {
        let repo = try repo("one"), client = try await GitClient.open(repo.root)
        try repo.write("one.txt", "stashed\n")
        _ = try await client.stash("mine", withNewFiles: true, environment: environment)
        try repo.write("one.txt", "other\n")
        try repo.commitAll("other")
        let stash = try #require(try await client.stashes().first)
        #expect(try await client.apply(stash, drops: true, environment: environment) == .stopped(conflicts: 1))
        #expect(try await client.stashes().count == 1 && client.operation() == nil)
    }

    @Test func tags() async throws {
        let remote = try repo("one"), repo = try clone(of: remote), client = try await GitClient.open(repo.root)
        try await client.createTag("v1", at: "HEAD", environment: environment)
        await #expect(throws: GitError.self) { try await client.createTag("a b", at: "HEAD", environment: environment) }
        #expect(try await client.pushTag("v1", environment: environment) == "origin" && git(remote, "tag") == "v1")
        #expect(try await client.isPublished("HEAD"))
        try await client.deleteTag("v1", environment: environment)
        #expect(try git(repo, "tag").isEmpty)
    }
}
