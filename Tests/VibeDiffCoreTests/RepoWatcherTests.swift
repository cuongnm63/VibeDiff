import Foundation
import os
import Testing
@testable import VibeDiffCore

@Suite(.serialized) @MainActor struct RepoWatcherTests {
    private func layout(_ repo: TemporaryRepo) -> RepoLayout {
        RepoLayout(root: repo.root, gitDirectory: repo.url(".git"), commonDirectory: repo.url(".git"))
    }

    private func counter() -> (count: OSAllocatedUnfairLock<Int>, bump: @Sendable () -> Void) {
        let count = OSAllocatedUnfairLock(initialState: 0)
        return (count, { count.withLock { $0 += 1 } })
    }

    @Test func reportsAnEditedFile() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        let (count, bump) = counter()
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump)
        try repo.write("a.ts", "changed\n")
        #expect(await eventually { count.withLock { $0 } > 0 })
        withExtendedLifetime(watcher) {}
    }

    @Test func reportsAFileInsideANewFolder() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump)
        try repo.write("src/deep/new.ts")
        #expect(await eventually { count.withLock { $0 } > 0 })
        withExtendedLifetime(watcher) {}
    }

    @Test func reportsAGitDirectoryChange() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        let (count, bump) = counter()
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump)
        try repo.git("checkout", "-q", "-b", "other")
        try repo.write("b.ts")
        try repo.git("add", "b.ts")
        #expect(await eventually { count.withLock { $0 } > 0 })
        withExtendedLifetime(watcher) {}
    }

    @Test func ignoresDependencyFolders() async throws {
        let repo = try TemporaryRepo()
        try FileManager.default.createDirectory(at: repo.url("web"), withIntermediateDirectories: true)
        let (count, bump) = counter()
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump)
        // Events from just before the start (creating the repository) can still arrive.
        try await Task.sleep(for: .seconds(1))
        count.withLock { $0 = 0 }
        try repo.write("node_modules/pkg/index.js")
        try repo.write("web/node_modules/pkg/index.js")
        try await Task.sleep(for: .seconds(1))
        #expect(count.withLock { $0 } == 0)
        withExtendedLifetime(watcher) {}
    }

    @Test func staysQuietWhenNothingHappens() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump)
        try await Task.sleep(for: .seconds(1))
        count.withLock { $0 = 0 }
        try await Task.sleep(for: .seconds(1))
        #expect(count.withLock { $0 } == 0)
        withExtendedLifetime(watcher) {}
    }

    @Test func stopsWhenReleased() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        var watcher: RepoWatcher? = RepoWatcher(layout: layout(repo), onChange: bump)
        try repo.write("a.ts")
        #expect(await eventually { count.withLock { $0 } > 0 })
        _ = watcher
        watcher = nil
        try await Task.sleep(for: .milliseconds(200))
        let before = count.withLock { $0 }
        try repo.write("b.ts")
        try await Task.sleep(for: .seconds(1))
        #expect(count.withLock { $0 } == before)
    }

    @Test func survivesCreatingAndReleasingManyWatchersDuringEvents() async throws {
        let repo = try TemporaryRepo()
        let (_, bump) = counter()
        for round in 0..<50 {
            let watcher = RepoWatcher(layout: layout(repo), onChange: bump)
            try repo.write("f\(round).ts")
            withExtendedLifetime(watcher) {}
        }
        try await Task.sleep(for: .milliseconds(500))
    }

    @Test func watchesEachFolderOnce() throws {
        let repo = try TemporaryRepo()
        #expect(RepoWatcher.watchedPaths(layout(repo)) == [repo.root.path])
        let worktree = RepoLayout(root: repo.root, gitDirectory: repo.container.appendingPathComponent("gits/wt"), commonDirectory: repo.url(".git"))
        #expect(RepoWatcher.watchedPaths(worktree).count == 2)
    }

    @Test func filterSkipsDependencyFoldersAndKeepsSourceFiles() throws {
        let repo = try TemporaryRepo()
        let context = RepoWatcher.Context(layout: layout(repo), onChange: {})
        func relevant(_ path: String) -> Bool { path.withCString { context.isRelevant($0) } }
        #expect(relevant(repo.url("src/a.ts").path))
        #expect(relevant(repo.url("node_modules_x/a.ts").path))
        #expect(!relevant(repo.url("node_modules/a/b.js").path))
        #expect(!relevant(repo.url("web/node_modules").path))
        #expect(!relevant(repo.url(".git/objects/ab/cdef").path))
        #expect(relevant(repo.url(".git/index").path))
    }
}
