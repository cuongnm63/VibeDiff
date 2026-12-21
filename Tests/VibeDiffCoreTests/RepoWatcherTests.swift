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
        let context = RepoWatcher.Context(layout: layout(repo), onChange: {}, hasUnignored: nil)
        func relevant(_ path: String) -> Bool { path.withCString { context.isRelevant($0) } }
        #expect(relevant(repo.url("src/a.ts").path))
        #expect(relevant(repo.url("node_modules_x/a.ts").path))
        #expect(!relevant(repo.url("node_modules/a/b.js").path))
        #expect(!relevant(repo.url("web/node_modules").path))
        #expect(!relevant(repo.url(".git/objects/ab/cdef").path))
        #expect(relevant(repo.url(".git/index").path))
    }

    @Test func asksOnceForABatchAndOnlyRefreshesForUnignoredPaths() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        let asked = OSAllocatedUnfairLock(initialState: [[String]]())
        let answer = OSAllocatedUnfairLock(initialState: false)
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump, hasUnignored: { paths in
            asked.withLock { $0.append(paths) }
            return answer.withLock { $0 }
        })
        try await Task.sleep(for: .seconds(1))
        count.withLock { $0 = 0 }
        asked.withLock { $0 = [] }

        try repo.write("dist/a.js")
        // The new folder can come in a batch before its file.
        #expect(await eventually { asked.withLock { $0.flatMap { $0 } }.contains(repo.url("dist/a.js").path) })
        try await Task.sleep(for: .milliseconds(300))
        #expect(count.withLock { $0 } == 0)

        answer.withLock { $0 = true }
        try repo.write("dist/b.js")
        #expect(await eventually { count.withLock { $0 } > 0 })
        withExtendedLifetime(watcher) {}
    }

    @Test func gitDirectoryChangesRefreshWithoutAsking() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        let (count, bump) = counter()
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump, hasUnignored: { _ in
            asked.withLock { $0 += 1 }
            return false
        })
        try await Task.sleep(for: .seconds(1))
        count.withLock { $0 = 0 }
        asked.withLock { $0 = 0 }
        try repo.git("add", "a.ts")
        #expect(await eventually { count.withLock { $0 } > 0 })
        #expect(asked.withLock { $0 } == 0)
        withExtendedLifetime(watcher) {}
    }

    @Test func pathsThatArriveWhileAskingAreAskedAboutNext() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        let release = OSAllocatedUnfairLock(initialState: false)
        let asked = OSAllocatedUnfairLock(initialState: [[String]]())
        let watcher = RepoWatcher(layout: layout(repo), onChange: bump, hasUnignored: { paths in
            asked.withLock { $0.append(paths) }
            while !release.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(10)) }
            return paths.contains { $0.hasSuffix("keep.ts") }
        })
        try await Task.sleep(for: .seconds(1))
        count.withLock { $0 = 0 }
        asked.withLock { $0 = [] }

        try repo.write("dist/first.js")
        #expect(await eventually { asked.withLock { $0.count } == 1 })
        try repo.write("keep.ts")
        try await Task.sleep(for: .seconds(1))
        // The second path is only gathered while the first question is open.
        #expect(asked.withLock { $0.count } == 1)
        release.withLock { $0 = true }
        #expect(await eventually { count.withLock { $0 } > 0 })
        #expect(asked.withLock { $0.count } == 2)
        withExtendedLifetime(watcher) {}
    }

    private func feed(_ context: RepoWatcher.Context, _ paths: [String], flags: UInt32 = 0) {
        let strings = paths.map { strdup($0)! }
        defer { strings.forEach { free($0) } }
        let pointers = strings.map { UnsafePointer<CChar>($0) }
        let flagValues = [UInt32](repeating: flags, count: paths.count)
        pointers.withUnsafeBufferPointer { paths in
            flagValues.withUnsafeBufferPointer { flags in
                context.handle(count: paths.count, paths: paths.baseAddress!, flags: flags.baseAddress!)
            }
        }
    }

    @Test func largeBatchesDroppedEventsAndGitFolderRefreshWithoutAsking() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let context = RepoWatcher.Context(layout: layout(repo), onChange: bump, hasUnignored: { _ in
            asked.withLock { $0 += 1 }
            return false
        })
        feed(context, (0..<RepoWatcher.Context.askLimit + 1).map { repo.url("many/f\($0).ts").path })
        #expect(count.withLock { $0 } == 1)
        feed(context, [repo.url("a.ts").path], flags: UInt32(kFSEventStreamEventFlagMustScanSubDirs))
        #expect(count.withLock { $0 } == 2)
        feed(context, [repo.url(".git/index").path])
        #expect(count.withLock { $0 } == 3)
        #expect(asked.withLock { $0 } == 0)

        feed(context, [repo.url("a.ts").path])
        #expect(await eventually { asked.withLock { $0 } == 1 })
        #expect(count.withLock { $0 } == 3)
    }

    @Test func aFailedQuestionRefreshes() async throws {
        let repo = try TemporaryRepo()
        let (count, bump) = counter()
        // A repository the question cannot be asked in: the real answer function reports true.
        let client = GitClient(layout: RepoLayout(
            root: repo.container.appendingPathComponent("missing"), gitDirectory: repo.url(".git"), commonDirectory: repo.url(".git")))
        let context = RepoWatcher.Context(layout: layout(repo), onChange: bump, hasUnignored: { await client.hasUnignoredPaths($0) })
        feed(context, [repo.url("a.ts").path])
        #expect(await eventually { count.withLock { $0 } == 1 })
    }
}
