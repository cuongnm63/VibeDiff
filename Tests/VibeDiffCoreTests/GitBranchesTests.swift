import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite(.serialized) struct GitBranchesTests {
    private static let environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null"]

    private func repo() throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.commitAll()
        return repo
    }

    private func local(_ name: String) -> Branch { Branch(name: name, isRemote: false, date: .distantPast) }

    @Test func headNamesTheBranchOrTheCommit() async throws {
        let repo = try repo()
        let client = try await GitClient.open(repo.root)
        #expect(try await client.head() == .branch("main"))
        // A tag of the same name must not change how the branch is called.
        try repo.git("tag", "main")
        #expect(try await client.head() == .branch("main"))
        try repo.git("checkout", "-q", "--detach")
        let short = try repo.git("rev-parse", "--short", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(try await client.head() == .detached(short))
    }

    @Test func aRepositoryWithoutCommitsHasABranchNameAndNoBranches() async throws {
        let repo = try TemporaryRepo()
        let client = try await GitClient.open(repo.root)
        #expect(try await client.head() == .branch("main"))
        #expect(try await client.branches() == [])
    }

    @Test func listsLocalBranchesByDateThenOtherRemoteOnes() async throws {
        let repo = try repo()
        let commit = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git("switch", "-q", "-c", "fix/tên-dài")
        try repo.write("b.txt")
        try repo.git("add", "-A")
        try repo.git("-c", "user.name=Test User", "commit", "-q", "-m", "later", "--date=2030-01-01T00:00:00Z")
        for name in ["main", "feature/cart"] { try repo.git("update-ref", "refs/remotes/origin/\(name)", commit) }
        try repo.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        try repo.git("update-ref", "refs/heads/--orphan", commit)
        let branches = try await GitClient.open(repo.root).branches()
        #expect(Set(branches.filter { !$0.isRemote }.map(\.name)) == ["fix/tên-dài", "main"])
        #expect(branches.filter(\.isRemote).map(\.name) == ["origin/feature/cart"])
        #expect(branches.last?.isRemote == true)
        #expect(branches.allSatisfy { $0.date.timeIntervalSince1970 > 0 })
    }

    @Test func aRemoteBranchWithOtherCommitsThanTheLocalOneIsListed() async throws {
        let repo = try repo()
        let commit = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git("update-ref", "refs/remotes/origin/main", commit)
        let client = try await GitClient.open(repo.root)
        #expect(try await client.branches().map(\.name) == ["main"])
        try repo.write("b.txt")
        try repo.commitAll()
        let remote = try #require(try await client.branches().last)
        #expect(remote.name == "origin/main" && remote.isRemote && remote.hasLocal)
    }

    @Test func switchesAndKeepsUncommittedWorkThatDoesNotConflict() async throws {
        let repo = try repo()
        try repo.git("branch", "other")
        try repo.write("a.txt", "unsaved\n")
        let client = try await GitClient.open(repo.root)
        try await client.switchTo(local("other"), environment: Self.environment)
        #expect(try await client.head() == .branch("other"))
        #expect(try String(contentsOf: repo.url("a.txt"), encoding: .utf8) == "unsaved\n")
    }

    @Test func refusesWhenUncommittedWorkWouldBeLost() async throws {
        let repo = try repo()
        try repo.git("switch", "-q", "-c", "other")
        try repo.write("a.txt", "two\n")
        try repo.write("new.txt", "theirs\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        let client = try await GitClient.open(repo.root)

        try repo.write("a.txt", "unsaved\n")
        var error = await #expect(throws: GitError.self) { try await client.switchTo(local("other"), environment: Self.environment) }
        #expect(error?.message.contains("a.txt") == true)
        #expect(try String(contentsOf: repo.url("a.txt"), encoding: .utf8) == "unsaved\n")

        try repo.git("checkout", "-q", "--", "a.txt")
        try repo.write("new.txt", "mine\n")
        error = await #expect(throws: GitError.self) { try await client.switchTo(local("other"), environment: Self.environment) }
        #expect(error?.message.contains("new.txt") == true)
        #expect(try String(contentsOf: repo.url("new.txt"), encoding: .utf8) == "mine\n")
        #expect(try await client.head() == .branch("main"))
    }

    @Test func aRemoteBranchGetsALocalOneThatTracksIt() async throws {
        let origin = try repo()
        try origin.git("branch", "feature/cart")
        let clone = origin.container.appendingPathComponent("clone")
        try origin.git("clone", "-q", origin.root.path, clone.path)
        let client = try await GitClient.open(clone)
        let branch = try #require(try await client.branches().first(where: \.isRemote))
        #expect(branch.name == "origin/feature/cart")
        try await client.switchTo(branch, environment: Self.environment)
        #expect(try await client.head() == .branch("feature/cart"))
        #expect(try origin.git("rev-parse", "--abbrev-ref", "@{upstream}", in: clone) == "origin/feature/cart\n")
        #expect(try await client.branches().contains(where: \.isRemote) == false)
    }

    @Test func runsHooksAndFindsFiltersThroughTheGivenPath() async throws {
        let repo = try repo()
        try repo.git("switch", "-q", "-c", "other")
        try repo.write(".gitattributes", "*.up filter=upper\n")
        try repo.write("word.up", "quiet\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        try repo.git("config", "filter.upper.smudge", "vibediff-test-upper")
        try repo.git("config", "filter.upper.required", "true")
        let tools = try TemporaryFolder()
        try tools.executable("vibediff-test-upper", "#!/bin/sh\ntr a-z A-Z\n")
        let hook = repo.url(".git/hooks/post-checkout")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Left running, with the output still open: the switch must not wait for it.
        try "#!/bin/sh\ntouch hook-ran\nsleep 6 &\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        let client = try await GitClient.open(repo.root)
        let start = ContinuousClock.now
        try await client.switchTo(local("other"), environment: ["PATH": tools.url.path + ":/usr/bin:/bin", "HOME": "/var/empty"])
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(try String(contentsOf: repo.url("word.up"), encoding: .utf8) == "QUIET\n")
        #expect(FileManager.default.fileExists(atPath: repo.url("hook-ran").path))
    }

    @Test func aFailingHookAfterTheSwitchIsAWarning() async throws {
        let repo = try repo()
        try repo.git("branch", "other")
        let hook = repo.url(".git/hooks/post-checkout")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho no tool >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let client = try await GitClient.open(repo.root)
        let notice = try await client.switchTo(local("other"), environment: Self.environment)
        guard case .hookFailed(let detail)? = notice else { Issue.record("no notice"); return }
        #expect(detail.contains("no tool"))
        #expect(try await client.head() == .branch("other"))
    }

    @Test func refusesToReplaceIgnoredFilesAndFolders() async throws {
        let repo = try repo()
        try repo.git("switch", "-q", "-c", "env")
        try repo.write(".env", "theirs\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "-c", "file", "main")
        try repo.write("build", "a file\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        try repo.write(".gitignore", ".env\nbuild\n")
        try repo.commitAll()
        try repo.write(".env", "my secret\n")
        try repo.write("build/out.js", "mine\n")
        let client = try await GitClient.open(repo.root)
        for name in ["env", "file"] {
            await #expect(throws: GitError.self) { try await client.switchTo(local(name), environment: Self.environment) }
        }
        #expect(try String(contentsOf: repo.url(".env"), encoding: .utf8) == "my secret\n")
        #expect(try String(contentsOf: repo.url("build/out.js"), encoding: .utf8) == "mine\n")
        #expect(try await client.head() == .branch("main"))
    }

    @Test func namesCommitsThatNoBranchHolds() async throws {
        let repo = try repo()
        try repo.git("checkout", "-q", "--detach")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.switchTo(local("main"), environment: Self.environment) == nil)
        try repo.git("checkout", "-q", "--detach")
        try repo.write("b.txt")
        try repo.commitAll()
        let commit = try repo.git("rev-parse", "--short", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(try await client.switchTo(local("main"), environment: Self.environment) == .leftCommits(count: 1, commit: commit))
    }

    @Test func aLocalBranchMayBeCalledLikeARemoteOneAndHaveAccents() async throws {
        let repo = try repo()
        let commit = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git("remote", "add", "origin", repo.root.path)
        try repo.git("update-ref", "refs/remotes/origin/tên-dài", commit)
        try repo.git("update-ref", "refs/heads/origin/tên-dài", commit)
        try repo.git("pack-refs", "--all")
        try repo.git("config", "core.precomposeunicode", "false")
        let client = try await GitClient.open(repo.root)
        let branches = try await client.branches().filter { $0.name == "origin/tên-dài" }
        #expect(branches.count == 2 && Set(branches.map(\.reference)).count == 2)
        for branch in branches {
            try await client.switchTo(branch, environment: Self.environment)
            let name = try repo.git("symbolic-ref", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
            let expected = "refs/heads/" + (branch.isRemote ? "tên-dài" : "origin/tên-dài")
            #expect(Array(name.utf8) == Array(expected.precomposedStringWithCanonicalMapping.utf8))
        }
    }
}

@Suite(.serialized) @MainActor struct ProjectModelBranchTests {
    @Test func followsTheBranchAndSwitchesIt() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.commitAll()
        try repo.git("branch", "other")
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { try await $0.load($1, since: $2) }
        model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"] }
        defer { model.stop() }
        #expect(model.head == nil)
        model.start()
        #expect(await eventually { model.head == .branch("main") && model.isWatching })

        try repo.git("switch", "-q", "other")
        #expect(await eventually { model.head == .branch("other") })

        let main = try #require(try await model.branches().first { $0.name == "main" })
        try await model.switchTo(main)
        #expect(model.activity == nil)
        #expect(await eventually { model.head == .branch("main") })

        await #expect(throws: GitError.self) { try await model.switchTo(Branch(name: "gone", isRemote: false, date: .now)) }
        #expect(model.activity == nil && model.head == .branch("main"))
    }
}
