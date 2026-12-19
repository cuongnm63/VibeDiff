import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

/// `feature` and `main` both go on from one commit; `feature` is checked out.
@Suite(.serialized) struct GitActionsTests {
    private static let environment = [
        "PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_AUTHOR_NAME": "Test User", "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test User", "GIT_COMMITTER_EMAIL": "test@example.com",
    ]
    private static let main = Branch(name: "main", isRemote: false, date: .distantPast)
    private static let feature = Branch(name: "feature", isRemote: false, date: .distantPast)

    private func repo(ours: [String: String] = ["ours.txt": "ours\n"], theirs: [String: String] = ["theirs.txt": "theirs\n"]) throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.write(".gitignore", ".env\nbuild\n")
        try repo.commitAll("first")
        try repo.git("switch", "-q", "-c", "feature")
        for (path, text) in ours { try repo.write(path, text) }
        try repo.commitAll("ours")
        try repo.git("switch", "-q", "main")
        for (path, text) in theirs { try repo.write(path, text); try repo.git("add", "-f", path) }
        try repo.commitAll("theirs")
        try repo.git("switch", "-q", "feature")
        return repo
    }

    private func conflicted() throws -> TemporaryRepo {
        try repo(ours: ["a.txt": "ours\n"], theirs: ["a.txt": "theirs\n"])
    }

    private func text(_ repo: TemporaryRepo, _ path: String) -> String? { try? String(contentsOf: repo.url(path), encoding: .utf8) }
    private func line(_ repo: TemporaryRepo, _ arguments: String...) throws -> String {
        try TemporaryRepo.git(arguments, in: repo.root).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Merge and rebase

    @Test func mergesWithGitsOwnMessage() async throws {
        let repo = try repo()
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .done)
        #expect(try line(repo, "log", "-1", "--format=%s") == "Merge branch 'main' into feature")
        #expect(text(repo, "theirs.txt") == "theirs\n" && text(repo, "ours.txt") == "ours\n")
        #expect(try await client.merge(Self.main, environment: Self.environment) == .upToDate)
    }

    @Test func aTagOfTheSameNameIsNotMerged() async throws {
        let repo = try repo()
        try repo.git("tag", "main", "feature~1")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .done)
        #expect(text(repo, "theirs.txt") == "theirs\n")
    }

    @Test func rebasesOntoABranch() async throws {
        let repo = try repo()
        let client = try await GitClient.open(repo.root)
        #expect(try await client.rebase(onto: Self.main, environment: Self.environment) == .done)
        #expect(try await client.head() == .branch("feature"))
        #expect(try line(repo, "log", "--format=%s") == "ours\ntheirs\nfirst")
        #expect(try await client.rebase(onto: Self.main, environment: Self.environment) == .upToDate)
    }

    @Test func aRebaseOntoAnAncestorKeepsMerges() async throws {
        let repo = try repo()
        try repo.git("merge", "-q", "--no-edit", "main")
        let before = try line(repo, "rev-parse", "HEAD")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.rebase(onto: Self.main, environment: Self.environment) == .upToDate)
        #expect(try line(repo, "rev-parse", "HEAD") == before)
    }

    @Test func uncommittedWorkInTheWayIsKeptAndNothingIsStashed() async throws {
        let repo = try conflicted()
        try repo.git("config", "rebase.autoStash", "true")
        try repo.git("config", "merge.autoStash", "true")
        try repo.write("a.txt", "unsaved\n")
        let client = try await GitClient.open(repo.root)
        await #expect(throws: GitError.self) { try await client.merge(Self.main, environment: Self.environment) }
        await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, environment: Self.environment) }
        #expect(text(repo, "a.txt") == "unsaved\n" && client.operation() == nil)
        #expect(try line(repo, "stash", "list") == "")
    }

    @Test func refusesToReplaceIgnoredFiles() async throws {
        let repo = try repo(theirs: [".env": "theirs\n"])
        try repo.write(".env", "my secret\n")
        let client = try await GitClient.open(repo.root)
        for rebase in [false, true] {
            let error = await #expect(throws: GitError.self) {
                _ = rebase ? try await client.rebase(onto: Self.main, environment: Self.environment)
                    : try await client.merge(Self.main, environment: Self.environment)
            }
            #expect(error?.message.contains(".env") == true)
        }
        #expect(text(repo, ".env") == "my secret\n" && client.operation() == nil)
        try repo.remove(".env")
        #expect(try await client.merge(Self.main, environment: Self.environment) == .done)
    }

    @Test func refusesToReplaceAnIgnoredFolderOrAFileInIt() async throws {
        for theirs in ["build", "build/out.js"] {
            let repo = try repo(theirs: [theirs: "theirs\n"])
            try repo.write("build/out.js", "mine\n")
            let client = try await GitClient.open(repo.root)
            await #expect(throws: GitError.self) { try await client.merge(Self.main, environment: Self.environment) }
            await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, environment: Self.environment) }
            #expect(text(repo, "build/out.js") == "mine\n")
        }
    }

    @Test func refusesToReplaceAnIgnoredFileThatACommitOnlyPassesBy() async throws {
        let repo = try repo()
        try repo.write(".env", "old\n")
        try repo.git("add", "-f", ".env")
        try repo.commitAll("add")
        try repo.git("rm", "-q", ".env")
        try repo.commitAll("remove")
        try repo.write(".env", "my secret\n")
        let client = try await GitClient.open(repo.root)
        await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, environment: Self.environment) }
        #expect(text(repo, ".env") == "my secret\n")
        // A merge does not touch it.
        #expect(try await client.merge(Self.main, environment: Self.environment) == .done)
        #expect(text(repo, ".env") == "my secret\n")
    }

    @Test func keepsIgnoredFilesNextToOtherNewOnes() async throws {
        let repo = try repo(theirs: ["conf/.env": "theirs\n", "conf/x": "x\n"])
        try repo.write("conf/.env", "my secret\n")
        try repo.write("conf/notes.txt", "notes\n")
        let client = try await GitClient.open(repo.root)
        await #expect(throws: GitError.self) { try await client.merge(Self.main, environment: Self.environment) }
        await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, environment: Self.environment) }
        #expect(text(repo, "conf/.env") == "my secret\n" && client.operation() == nil)
    }

    @Test func keepsAFileThatIsIgnoredOnlyOnTheWay() async throws {
        let repo = try repo(theirs: [".gitignore": ".env\nbuild\nlocal.txt\n"])
        try repo.write("local.txt", "old\n")
        try repo.commitAll("add")
        try repo.git("rm", "-q", "local.txt")
        try repo.commitAll("remove")
        try repo.write("local.txt", "my secret\n")
        let client = try await GitClient.open(repo.root)
        await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, environment: Self.environment) }
        #expect(text(repo, "local.txt") == "my secret\n" && client.operation() == nil)
    }

    @Test func keepsAFileThatACommitChangesAndALaterOneStopsTracking() async throws {
        let repo = try TemporaryRepo()
        try repo.write(".env", "one\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "-c", "feature")
        try repo.write(".env", "two\n")
        try repo.commitAll()
        try repo.git("rm", "-q", "--cached", ".env")
        try repo.write(".gitignore", ".env\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        try repo.git("rm", "-q", "-f", ".env")
        try repo.commitAll()
        try repo.git("switch", "-q", "feature")
        try repo.write(".env", "my secret\n")
        let client = try await GitClient.open(repo.root)
        await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, environment: Self.environment) }
        #expect(text(repo, ".env") == "my secret\n" && client.operation() == nil)
    }

    @Test func aNameThatChangesOnlyInCaseIsNotInItsOwnWay() async throws {
        let repo = try repo(ours: ["Readme.md": "x\n"], theirs: ["other.txt": "x\n"])
        try repo.git("switch", "-q", "main")
        try repo.git("merge", "-q", "--no-edit", "feature")
        try repo.git("mv", "Readme.md", "README.md")
        try repo.commitAll("rename")
        try repo.git("switch", "-q", "feature")
        #expect(try await GitClient.open(repo.root).merge(Self.main, environment: Self.environment) == .done)
    }

    @Test func aFolderInPlaceOfATrackedLinkIsNotInTheWay() async throws {
        let repo = try TemporaryRepo()
        try repo.write("shared/x.txt", "x\n")
        try FileManager.default.createSymbolicLink(atPath: repo.url("conf").path, withDestinationPath: "shared")
        try repo.commitAll()
        try repo.git("switch", "-q", "-c", "feature")
        try repo.write("b.txt")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        try repo.git("rm", "-q", "conf")
        try repo.write("conf/x.txt", "theirs\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "feature")
        #expect(try await GitClient.open(repo.root).merge(Self.main, environment: Self.environment) == .done)
        #expect(text(repo, "conf/x.txt") == "theirs\n" && text(repo, "shared/x.txt") == "x\n")
    }

    @Test func refusesWhenAnotherBranchIsCheckedOutByNow() async throws {
        let repo = try repo()
        try repo.git("switch", "-q", "-c", "other")
        let before = try line(repo, "rev-parse", "HEAD")
        let client = try await GitClient.open(repo.root)
        await #expect(throws: GitError.self) { try await client.merge(Self.main, into: "feature", environment: Self.environment) }
        await #expect(throws: GitError.self) { try await client.rebase(onto: Self.main, current: "feature", environment: Self.environment) }
        #expect(try line(repo, "rev-parse", "HEAD") == before)
    }

    @Test func gitSettingsDoNotLeaveAMergeHalfDone() async throws {
        for option in ["--no-commit", "--squash"] {
            let repo = try repo()
            try repo.git("config", "branch.feature.mergeOptions", option)
            let client = try await GitClient.open(repo.root)
            #expect(try await client.merge(Self.main, environment: Self.environment) == .done)
            #expect(client.operation() == nil)
            #expect(try line(repo, "status", "--porcelain") == "")
        }
    }

    // MARK: Conflicts

    @Test func anAnswerAboutAnEndedOperationDoesNothing() async throws {
        let repo = try conflicted()
        let client = try await GitClient.open(repo.root)
        _ = try await client.merge(Self.main, environment: Self.environment)
        let merge = try #require(client.operationID())
        try repo.git("merge", "--abort")
        await #expect(throws: GitError.self) { try await client.abortOperation(merge, environment: Self.environment) }
        _ = try await client.rebase(onto: Self.main, environment: Self.environment)
        await #expect(throws: GitError.self) { try await client.abortOperation(merge, environment: Self.environment) }
        await #expect(throws: GitError.self) { try await client.continueOperation(merge, environment: Self.environment) }
        #expect(client.operation() == .rebasing(branch: "feature"))
    }

    @Test func aVersionThatIsBinaryForGitNeedsADecision() async throws {
        let repo = try repo(ours: ["a.txt": "ours\n"], theirs: ["a.txt": "a\0theirs\n"])
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        #expect(text(repo, "a.txt") == "ours\n")
        await #expect(throws: GitError.self) { try await client.continueOperation(environment: Self.environment) }
        #expect(client.operation() == .merging)
    }

    @Test func aCommonVersionThatIsBinaryNeedsADecisionToo() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "a\0base\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "-c", "feature")
        try repo.write("a.txt", "ours\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        try repo.write("a.txt", "theirs\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "feature")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        await #expect(throws: GitError.self) { try await client.continueOperation(environment: Self.environment) }
    }

    @Test func continueKeepsIgnoredFilesMadeWhileTheRebaseWaited() async throws {
        let repo = try conflicted()
        try repo.write("build/out.txt", "committed\n")
        try repo.git("add", "-f", "build/out.txt")
        try repo.commitAll("output")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.rebase(onto: Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        try repo.write("build/out.txt", "mine\n")
        try repo.write("a.txt", "both\n")
        let error = await #expect(throws: GitError.self) { try await client.continueOperation(environment: Self.environment) }
        #expect(error?.message.contains("build/out.txt") == true && text(repo, "build/out.txt") == "mine\n")
        try repo.remove("build/out.txt")
        #expect(try await client.continueOperation(environment: Self.environment) == .done)
    }

    @Test func aMergeDriverOfTheUserNeedsADecision() async throws {
        let repo = try conflicted()
        try repo.git("config", "merge.default", "binary")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        await #expect(throws: GitError.self) { try await client.continueOperation(environment: Self.environment) }
    }

    @Test func thousandsOfConflictsCanBeContinued() async throws {
        let count = 5_000
        let files = { (text: String) in Dictionary(uniqueKeysWithValues: (0..<count).map { ("many/file-\($0).txt", text) }) }
        let repo = try TemporaryRepo()
        for (path, text) in files("one\n") { try repo.write(path, text) }
        try repo.commitAll()
        try repo.git("switch", "-q", "-c", "feature")
        for (path, text) in files("ours\n") { try repo.write(path, text) }
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        for (path, text) in files("theirs\n") { try repo.write(path, text) }
        try repo.commitAll()
        try repo.git("switch", "-q", "feature")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: count))
        for (path, text) in files("both\n") { try repo.write(path, text) }
        #expect(try await client.continueOperation(environment: Self.environment) == .done)
    }

    @Test func abortAlsoDropsWhatWasEditedInAMergedFile() async throws {
        let repo = try repo(ours: ["a.txt": "ours\n", "mine.txt": "mine\n"], theirs: ["a.txt": "theirs\n", "n.txt": "n\n"])
        // Edited before the merge, and no part of it.
        try repo.write("mine.txt", "unsaved\n")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        try repo.write("n.txt", "edited\n")
        try await client.abortOperation(environment: Self.environment)
        #expect(client.operation() == nil && text(repo, "n.txt") == nil)
        #expect(text(repo, "mine.txt") == "unsaved\n" && text(repo, "a.txt") == "ours\n")
    }

    @Test func conflictsThatGitRemembersOnlyNeedContinue() async throws {
        let repo = try conflicted()
        try repo.git("config", "rerere.enabled", "true")
        try repo.git("config", "rerere.autoupdate", "true")
        let client = try await GitClient.open(repo.root)
        _ = try await client.merge(Self.main, environment: Self.environment)
        try repo.write("a.txt", "both\n")
        _ = try await client.continueOperation(environment: Self.environment)
        try repo.git("reset", "-q", "--hard", "HEAD~1")
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 0))
        #expect(try await client.continueOperation(environment: Self.environment) == .done)
    }

    @Test func aMergeStopsAtAConflictAndGoesOnWhenItIsResolved() async throws {
        let repo = try conflicted()
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        #expect(client.operation() == .merging)
        let file = try #require(try await client.changedFiles(since: "HEAD").first)
        #expect(file.isConflicted && file.status == .modified)
        guard case .diff(let diff) = try await client.load(file, since: "HEAD") else { Issue.record("no diff"); return }
        #expect(!diff.hunks.isEmpty)

        var error = await #expect(throws: GitError.self) { try await client.continueOperation(environment: Self.environment) }
        #expect(error?.message.contains("markers") == true && error?.message.contains("a.txt") == true)
        error = await #expect(throws: GitError.self) { try await client.merge(Self.main, environment: Self.environment) }
        #expect(error?.message.contains("Continue or abort") == true)

        try repo.write("a.txt", "both\n")
        #expect(try await client.continueOperation(environment: Self.environment) == .done)
        #expect(client.operation() == nil)
        #expect(try line(repo, "show", "HEAD:a.txt") == "both")
        #expect(try line(repo, "rev-list", "--parents", "-1", "HEAD").split(separator: " ").count == 3)
    }

    @Test func aRebaseStopsAtEveryConflict() async throws {
        let repo = try conflicted()
        try repo.write("a.txt", "ours again\n")
        try repo.commitAll("again")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.rebase(onto: Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        #expect(client.operation() == .rebasing(branch: "feature"))
        try repo.write("a.txt", "joined\n")
        #expect(try await client.continueOperation(environment: Self.environment) == .stopped(conflicts: 1))
        try repo.write("a.txt", "joined again\n")
        #expect(try await client.continueOperation(environment: Self.environment) == .done)
        #expect(try await client.head() == .branch("feature") && client.operation() == nil)
        #expect(try line(repo, "log", "--format=%s") == "again\nours\ntheirs\nfirst")
    }

    @Test func abortGoesBack() async throws {
        let repo = try conflicted()
        let before = try line(repo, "rev-parse", "HEAD")
        let client = try await GitClient.open(repo.root)
        for rebase in [false, true] {
            _ = rebase ? try await client.rebase(onto: Self.main, environment: Self.environment)
                : try await client.merge(Self.main, environment: Self.environment)
            #expect(client.operation() != nil)
            try await client.abortOperation(environment: Self.environment)
            #expect(client.operation() == nil && text(repo, "a.txt") == "ours\n")
            #expect(try line(repo, "rev-parse", "HEAD") == before)
            #expect(try await client.head() == .branch("feature"))
        }
    }

    @Test func conflictsWithoutMarkersNeedADecision() async throws {
        let repo = try repo(ours: ["pic.bin": "a\0ours", "kept.txt": "ours\n", "a.txt": "ours\n"], theirs: ["pic.bin": "a\0theirs", "a.txt": "theirs\n"])
        try repo.git("rm", "-q", "a.txt")
        try repo.commitAll("delete")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 2))
        #expect(Set(try await client.changedFiles(since: "HEAD").filter(\.isConflicted).map(\.path)) == ["a.txt", "pic.bin"])
        let error = await #expect(throws: GitError.self) { try await client.continueOperation(environment: Self.environment) }
        #expect(error?.message.contains("pic.bin") == true && error?.message.contains("a.txt") == true && error?.message.contains("markers") == false)
        #expect(try await client.unmergedFiles().count == 2)
        try repo.git("rm", "-q", "a.txt")
        try repo.git("add", "pic.bin")
        #expect(try await client.continueOperation(environment: Self.environment) == .done)
    }

    @Test func aConflictThatLeavesTheFileAsInHeadIsListed() async throws {
        let repo = try repo(ours: ["a.txt": "ours\n"], theirs: ["b.txt": "b\n"])
        try repo.git("switch", "-q", "main")
        try repo.git("rm", "-q", "a.txt")
        try repo.commitAll("delete")
        try repo.git("switch", "-q", "feature")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.merge(Self.main, environment: Self.environment) == .stopped(conflicts: 1))
        #expect(try await client.changedFiles(since: "HEAD").contains(ChangedFile(path: "a.txt", status: .modified, isConflicted: true)))
    }

    @Test func aFailingHookIsAnErrorAndLeavesTheMergeOpen() async throws {
        let repo = try repo()
        let hook = repo.url(".git/hooks/pre-merge-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho not today >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let client = try await GitClient.open(repo.root)
        let error = await #expect(throws: GitError.self) { try await client.merge(Self.main, environment: Self.environment) }
        #expect(error?.message.contains("not today") == true && client.operation() == .merging)
        try await client.abortOperation(environment: Self.environment)
        #expect(text(repo, "theirs.txt") == nil)
    }

    @Test(arguments: [("a\n<<<<<<< HEAD\n", true), (">>>>>>> main\n", true), ("a <<<<<<< b\n=======\n", false), ("", false)])
    func findsConflictMarkers(_ text: String, _ expected: Bool) {
        #expect(GitClient.hasConflictMarkers(Data(text.utf8)) == expected)
    }

    // MARK: Fetch and push

    /// `repo` with a bare `origin` that has `main`.
    private func published() throws -> (repo: TemporaryRepo, origin: URL) {
        let repo = try repo()
        let origin = repo.container.appendingPathComponent("origin.git")
        try repo.git("init", "-q", "--bare", "-b", "main", origin.path)
        try repo.git("remote", "add", "origin", origin.path)
        try repo.git("push", "-q", "-u", "origin", "main")
        try repo.git("remote", "set-head", "origin", "main")
        return (repo, origin)
    }

    private func planned(_ client: GitClient) async throws -> PushPlan? {
        try await client.pushPlan(environment: Self.environment, stopper: GitStopper())
    }

    private func push(_ client: GitClient, _ plan: PushPlan?) async throws {
        try await client.push(try #require(plan), environment: Self.environment, stopper: GitStopper())
    }

    @Test func createsTheBranchOnTheRemoteAndThenPushesToIt() async throws {
        let (repo, origin) = try published()
        let client = try await GitClient.open(repo.root)
        var plan = try #require(try await planned(client))
        #expect(plan.kind == .create && plan.remote == "origin" && plan.ahead == 1 && plan.setsUpstream)
        #expect(plan.commits.count == 1 && plan.commits[0].hasSuffix(" ours"))
        try await push(client, plan)
        #expect(try repo.git("rev-parse", "feature", in: origin) == repo.git("rev-parse", "feature"))
        #expect(try line(repo, "rev-parse", "--abbrev-ref", "@{upstream}") == "origin/feature")
        #expect(try await planned(client)?.kind == .nothing)

        try repo.write("more.txt")
        try repo.commitAll("more")
        plan = try #require(try await planned(client))
        #expect(plan.kind == .push && plan.ahead == 1 && !plan.setsUpstream)
        try repo.commitAllowingEmpty("later")
        // The question was about another commit.
        await #expect(throws: GitError.self) { try await push(client, plan) }
        try await push(client, try await planned(client))
        #expect(try await planned(client)?.kind == .nothing)
    }

    @Test func aBranchMadeFromAnotherIsNotPushedToThatOne() async throws {
        let (repo, origin) = try published()
        try repo.git("switch", "-q", "-c", "fix", "--track", "origin/main")
        try repo.commitAllowingEmpty("fix")
        let client = try await GitClient.open(repo.root)
        let before = try repo.git("rev-parse", "main", in: origin)
        let plan = try #require(try await planned(client))
        #expect(plan.kind == .create && plan.branch == "fix" && !plan.setsUpstream && plan.ahead == 1)
        try await push(client, plan)
        #expect(try repo.git("rev-parse", "main", in: origin) == before)
        #expect(try repo.git("rev-parse", "fix", in: origin) == repo.git("rev-parse", "fix"))
    }

    @Test func aRebasedBranchNeedsAForcePushThatNamesWhatIsLost() async throws {
        let (repo, origin) = try published()
        try repo.git("push", "-q", "-u", "origin", "feature")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.rebase(onto: Self.main, environment: Self.environment) == .done)
        var plan = try #require(try await planned(client))
        // The same change is in the rebased commit.
        #expect(plan.kind == .force && plan.behind == 1 && plan.lostCount == 0 && plan.lost.isEmpty)

        // Someone else pushes; this repository does not know yet.
        let other = repo.container.appendingPathComponent("other")
        try repo.git("clone", "-q", "-b", "feature", origin.path, other.path)
        try repo.git("commit", "-q", "--allow-empty", "-m", "base", in: other)
        try Data("x\n".utf8).write(to: other.appendingPathComponent("x.txt"))
        try repo.git("add", "-A", in: other)
        try repo.git("commit", "-q", "-m", "someone else", in: other)
        try repo.git("push", "-q", in: other)
        let theirs = try repo.git("rev-parse", "feature", in: origin)
        let error = await #expect(throws: GitError.self) { try await push(client, plan) }
        #expect(error?.message.contains("in the meantime") == true)
        #expect(try repo.git("rev-parse", "feature", in: origin) == theirs)

        // Without a fetch: the plan asks the remote.
        plan = try #require(try await planned(client))
        #expect(plan.kind == .force && plan.lost.contains { $0.hasSuffix("someone else") })
        try await push(client, plan)
        #expect(try repo.git("rev-parse", "feature", in: origin) == repo.git("rev-parse", "feature"))
    }

    @Test func neverForcesMainOrTheRemotesDefaultBranch() async throws {
        for name in ["main", "trunk"] {
            let (repo, origin) = try published()
            if name == "trunk" {
                try repo.git("branch", "-m", "main", "trunk")
                try repo.git("push", "-q", "-u", "origin", "trunk")
                // Nothing here knows which branch is the remote's default one.
                try repo.git("remote", "set-head", "origin", "--delete")
                try repo.git("symbolic-ref", "HEAD", "refs/heads/trunk", in: origin)
            }
            try repo.git("switch", "-q", name)
            try repo.git("commit", "-q", "--amend", "-m", "other")
            let before = try repo.git("rev-parse", name, in: origin)
            let client = try await GitClient.open(repo.root)
            let plan = try #require(try await planned(client))
            #expect(plan.kind == .protected)
            await #expect(throws: GitError.self) { try await push(client, plan) }
            #expect(try repo.git("rev-parse", name, in: origin) == before)
        }
    }

    @Test func nothingToPushWhenTheRemoteIsAhead() async throws {
        let (repo, _) = try published()
        try repo.git("push", "-q", "-u", "origin", "feature")
        try repo.git("reset", "-q", "--hard", "HEAD~1")
        #expect(try await planned(GitClient.open(repo.root))?.kind == .behind)
    }

    @Test func aBranchThatWasDeletedOnTheRemoteIsMadeAgain() async throws {
        let (repo, origin) = try published()
        try repo.git("push", "-q", "-u", "origin", "feature")
        try repo.git("branch", "-D", "feature", in: origin)
        let client = try await GitClient.open(repo.root)
        let plan = try #require(try await planned(client))
        #expect(plan.kind == .create)
        try await push(client, plan)
        #expect(try repo.git("rev-parse", "feature", in: origin) == repo.git("rev-parse", "feature"))
    }

    @Test func aBranchOfAForkIsNotPushedToOrigin() async throws {
        let (repo, origin) = try published()
        let fork = repo.container.appendingPathComponent("fork.git")
        try repo.git("init", "-q", "--bare", fork.path)
        try repo.git("config", "branch.feature.remote", fork.path)
        try repo.git("config", "branch.feature.merge", "refs/heads/feature")
        let error = await #expect(throws: GitError.self) { try await planned(GitClient.open(repo.root)) }
        #expect(error?.message.contains("no remote of this repository") == true && error?.message.contains("fork.git") == false)
        #expect(try repo.git("branch", "--list", "feature", in: origin) == "")
    }

    @Test func worksWithoutTrackingReferences() async throws {
        let (repo, origin) = try published()
        try repo.git("push", "-q", "-u", "origin", "feature")
        let clone = repo.container.appendingPathComponent("narrow")
        try repo.git("clone", "-q", "--single-branch", "-b", "main", origin.path, clone.path)
        try repo.git("switch", "-q", "-c", "other", in: clone)
        let client = try await GitClient.open(clone)
        try await push(client, try await planned(client))
        #expect(try await planned(client)?.kind == .nothing)
    }

    @Test func aChangeOfSpacesIsAChangeThatGetsLost() async throws {
        let (repo, origin) = try published()
        try repo.write("run.py", "if a:\n    b()\nc()\n")
        try repo.commitAll("work")
        try repo.git("push", "-q", "-u", "origin", "feature")
        let other = repo.container.appendingPathComponent("other")
        try repo.git("clone", "-q", "-b", "feature", origin.path, other.path)
        try Data("if a:\n    b()\n    c()\n".utf8).write(to: other.appendingPathComponent("run.py"))
        try repo.git("commit", "-q", "-a", "--amend", "-m", "indented", in: other)
        try repo.git("push", "-q", "--force", in: other)
        let plan = try #require(try await planned(GitClient.open(repo.root)))
        #expect(plan.kind == .force && plan.behind == 1 && plan.lostCount == 1 && plan.lost[0].hasSuffix(" indented"))
    }

    @Test func saysWhenThereIsNoRemoteOrNoBranch() async throws {
        let repo = try repo()
        let client = try await GitClient.open(repo.root)
        for work in [{ _ = try await planned(client) }, { try await client.fetch(environment: Self.environment, stopper: GitStopper()) }] as [() async throws -> Void] {
            let error = await #expect(throws: GitError.self) { try await work() }
            #expect(error?.message.contains("no remote") == true)
        }
        try repo.git("checkout", "-q", "--detach")
        #expect(try await planned(client) == nil)
    }

    @Test func aFetchCanBeStopped() async throws {
        let repo = try repo()
        let tools = try TemporaryFolder()
        // Stands for a server that never answers.
        let ssh = try tools.executable("ssh", "#!/bin/sh\necho $$ > \"$(dirname \"$0\")/pid\"\nexec sleep 60\n")
        try repo.git("remote", "add", "origin", "ssh://nowhere.invalid/x")
        let client = try await GitClient.open(repo.root)
        let stopper = GitStopper()
        var environment = Self.environment
        environment["GIT_SSH_COMMAND"] = "'\(ssh.path)'"
        environment["GIT_SSH_VARIANT"] = "simple"
        let complete = environment
        let fetch = Task { try await client.fetch(environment: complete, stopper: stopper) }
        let file = tools.url.appendingPathComponent("pid")
        #expect(await eventually { (try? String(contentsOf: file, encoding: .utf8))?.hasSuffix("\n") == true })
        let pid = try #require(pid_t(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        stopper.stop()
        await #expect(throws: CancellationError.self) { try await fetch.value }
        #expect(await eventually { kill(pid, 0) != 0 })
    }
}

extension TemporaryRepo {
    func commitAllowingEmpty(_ message: String) throws { try git("commit", "-q", "--allow-empty", "-m", message) }
}

@Suite(.serialized) @MainActor struct ProjectModelGitTests {
    @Test func followsAMergeFromConflictToEnd() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "-c", "other")
        try repo.write("a.txt", "theirs\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        try repo.write("a.txt", "ours\n")
        try repo.commitAll()
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { try await $0.load($1, since: $2) }
        model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null"] }
        defer { model.stop() }
        model.start()
        #expect(await eventually { model.head == .branch("main") && model.isWatching })
        let other = Branch(name: "other", isRemote: false, date: .now)

        var activities: [GitActivity?] = []
        model.onUpdate = { if activities.last != model.activity { activities.append(model.activity) } }
        #expect(try await model.merge(other, into: "main") == .stopped(conflicts: 1))
        #expect(model.operation == .merging && activities.contains(.merging) && model.activity == nil)
        #expect(await eventually { model.files.map(\.isConflicted) == [true] })

        // Ended in the terminal.
        try repo.git("merge", "--abort")
        #expect(await eventually { model.operation == nil && model.files.isEmpty })
        #expect(try await model.rebase("main", onto: other) == .stopped(conflicts: 1))
        #expect(model.operation == .rebasing(branch: "main"))
        try await model.abortOperation(model.operationID)
        #expect(model.operation == nil)
    }
}
