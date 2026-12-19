import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite(.serialized) struct CommitTests {
    private static let environment = [
        "PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_AUTHOR_NAME": "Test User", "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test User", "GIT_COMMITTER_EMAIL": "test@example.com",
    ]

    private func repo() throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        for name in ["a.txt", "b.txt", "c.txt", "old.txt"] { try repo.write(name, "\(name)\none\ntwo\nthree\n") }
        try repo.commitAll("first")
        return repo
    }

    private func line(_ repo: TemporaryRepo, _ arguments: String...) throws -> String {
        try TemporaryRepo.git(arguments, in: repo.root).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func changes(_ client: GitClient, _ paths: String...) async throws -> [ChangedFile] {
        let files = try await client.changedFiles(since: client.headRevision()).filter { paths.contains($0.path) }
        #expect(files.count == paths.count)
        return files
    }

    private func commit(_ client: GitClient, _ files: [ChangedFile], _ message: String = "work") async throws {
        try await client.commit(files, message: message, environment: Self.environment)
    }

    @Test func commitsOnlyTheChosenFilesAsTheyAreOnDisk() async throws {
        let repo = try repo()
        try repo.write("a.txt", "staged\n")
        try repo.git("add", "a.txt")
        try repo.write("a.txt", "newer\n")
        try repo.write("b.txt", "staged\n")
        try repo.git("add", "b.txt")
        try repo.remove("c.txt")
        try repo.git("mv", "old.txt", "new name.txt")
        for name in ["new.txt", "left.txt", "[ab].txt"] { try repo.write(name, "\(name)\n") }
        let client = try await GitClient.open(repo.root)
        try await commit(client, changes(client, "a.txt", "c.txt", "new name.txt", "new.txt", "[ab].txt"), "#12 Say more\n\n\"quoted\" đ\n")
        #expect(try line(repo, "log", "-1", "--format=%B") == "#12 Say more\n\n\"quoted\" đ")
        #expect(try line(repo, "show", "HEAD:a.txt") == "newer" && line(repo, "show", "HEAD:b.txt").hasPrefix("b.txt"))
        #expect(try line(repo, "ls-tree", "--name-only", "HEAD") == "[ab].txt\na.txt\nb.txt\nnew name.txt\nnew.txt")
        // What was staged and not chosen still is.
        #expect(try line(repo, "status", "--porcelain") == "M  b.txt\n?? left.txt")
    }

    @Test func aHookThatRefusesLeavesEverythingAsItWas() async throws {
        let repo = try repo()
        try repo.write("a.txt", "changed\n")
        try repo.write("new.txt", "new\n")
        try repo.write("added.txt", "added\n")
        try repo.git("add", "added.txt")
        let hook = repo.url(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'lint: 2 problems'\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let before = try line(repo, "status", "--porcelain"), head = try line(repo, "rev-parse", "HEAD")
        let client = try await GitClient.open(repo.root)
        let files = try await changes(client, "a.txt", "new.txt", "added.txt")
        let error = await #expect(throws: GitError.self) { try await commit(client, files) }
        #expect(error?.message.contains("lint: 2 problems") == true)
        #expect(try line(repo, "status", "--porcelain") == before && line(repo, "rev-parse", "HEAD") == head)
    }

    @Test func aStoppedCommitLeavesNothingBehind() async throws {
        let repo = try repo()
        try repo.write("a.txt", "changed\n")
        try repo.write("new.txt", "new\n")
        let hook = repo.url(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\ntouch .git/started\nsleep 30\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let before = try line(repo, "status", "--porcelain")
        let client = try await GitClient.open(repo.root), stopper = GitStopper()
        let files = try await changes(client, "a.txt", "new.txt")
        let work = Task { try await client.commit(files, message: "work", environment: Self.environment, stopper: stopper) }
        while !FileManager.default.fileExists(atPath: repo.url(".git/started").path) { try await Task.sleep(for: .milliseconds(20)) }
        stopper.stop()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(try line(repo, "status", "--porcelain") == before && line(repo, "log", "--format=%s") == "first")
        #expect(!FileManager.default.fileExists(atPath: repo.url(".git/index.lock").path))
    }

    @Test func theFirstCommitAndOneWithoutABranch() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        let client = try await GitClient.open(repo.root)
        try await commit(client, changes(client, "a.txt"))
        #expect(try line(repo, "ls-tree", "--name-only", "HEAD") == "a.txt")
        try repo.git("switch", "-q", "--detach")
        try await commit(client, changes(client, "b.txt"), "second")
        #expect(try line(repo, "log", "--format=%s") == "second\nwork")
    }

    @Test func refusesWhatTheUserDidNotSee() async throws {
        let repo = try repo()
        try repo.write("a.txt", "changed\n")
        let client = try await GitClient.open(repo.root)
        let files = try await changes(client, "a.txt")
        await #expect(throws: GitError.self) { try await client.commit(files, message: "work", on: .branch("other"), environment: Self.environment) }
        await #expect(throws: GitError.self) { try await commit(client, []) }
        await #expect(throws: GitError.self) { try await commit(client, files, "  \n") }
        #expect(try line(repo, "log", "--format=%s") == "first")
    }

    @Test func aNameThatChangesOnlyInCase() async throws {
        let repo = try repo()
        try repo.git("mv", "a.txt", "A.txt")
        try repo.write("b.txt", "changed\n")
        try repo.git("add", "b.txt")
        let client = try await GitClient.open(repo.root)
        let files = try await changes(client, "A.txt")
        let before = try line(repo, "status", "--porcelain")
        let error = await #expect(throws: GitError.self) { try await commit(client, files) }
        #expect(error?.message.contains("a.txt") == true)
        #expect(try line(repo, "status", "--porcelain") == before)
    }

    @Test func aFileThatGitStoppedTrackingIsNotPutBack() async throws {
        let repo = try repo()
        try repo.write(".env", "KEY=old\n")
        try repo.commitAll("mistake")
        try repo.git("rm", "-q", "--cached", ".env")
        try repo.write(".env", "KEY=new\n")
        try repo.write(".gitignore", ".env\n")
        let client = try await GitClient.open(repo.root)
        let files = try await changes(client, ".env", ".gitignore")
        #expect(files.first?.status == .deleted)
        let error = await #expect(throws: GitError.self) { try await commit(client, files) }
        #expect(error?.message.contains(".env") == true)
        try await commit(client, files.filter { $0.path == ".gitignore" })
        #expect(try line(repo, "status", "--porcelain") == "D  .env" && line(repo, "show", "HEAD:.env") == "KEY=old")
    }

    @Test func thousandsOfFiles() async throws {
        let repo = try repo()
        for index in 0..<5_000 { try repo.write("many/\(index).txt", "\(index)\n") }
        let client = try await GitClient.open(repo.root)
        try await commit(client, try await client.changedFiles(since: client.headRevision()))
        #expect(try line(repo, "status", "--porcelain").isEmpty)
    }
}
