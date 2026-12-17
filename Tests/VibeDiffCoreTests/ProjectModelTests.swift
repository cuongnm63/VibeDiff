import Foundation
import os
import Testing
@testable import VibeDiffCore

/// Holds a load of one file until the test lets it go.
private actor Hold {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !open { await withCheckedContinuation { waiters.append($0) } }
    }

    func release() {
        open = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@Suite(.serialized) @MainActor struct ProjectModelTests {
    private func paths(_ model: ProjectModel) -> [String] { model.files.map(\.path) }

    private func newText(_ model: ProjectModel) -> String? {
        if case .diff(let diff)? = model.loaded { return diff.new.text }
        return nil
    }

    // Git's temporary index copies go next to the repository, not into the folder other suites inspect.
    private func makeModel(_ repo: TemporaryRepo) -> ProjectModel {
        ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            try await client.load(file, since: base)
        }
    }

    private func repoWithChanges() throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        for path in ["a.ts", "src/b.ts", "src/c.ts", "src/auth/d.ts"] { try repo.write(path, "old\n") }
        try repo.commitAll()
        for path in ["a.ts", "src/b.ts", "src/c.ts", "src/auth/d.ts"] { try repo.write(path, "new \(path)\n") }
        return repo
    }

    @Test func folderThatIsNotARepositoryShowsAMessage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vibediff-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ProjectModel(folder: folder)
        model.start()
        #expect(await eventually { model.errorMessage != nil })
        #expect(model.errorMessage == ProjectModel.notARepositoryMessage)
        #expect(model.files.isEmpty)
    }

    @Test func listsFilesGroupedAndSelectsTheFirst() async throws {
        let repo = try repoWithChanges()
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { newText(model) != nil })
        #expect(paths(model) == ["a.ts", "src/b.ts", "src/c.ts", "src/auth/d.ts"])
        #expect(model.selection?.path == "a.ts")
        #expect(newText(model) == "new a.ts\n")
        #expect(model.groups.map(\.title) == [repo.root.lastPathComponent, "src", "src/auth"])
        #expect(model.errorMessage == nil)
    }

    @Test func showsAnEditMadeOutsideTheApp() async throws {
        let repo = try repoWithChanges()
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { newText(model) == "new a.ts\n" })
        try repo.write("a.ts", "edited\n")
        #expect(await eventually { newText(model) == "edited\n" })
        try repo.write("z.ts")
        #expect(await eventually { paths(model).contains("z.ts") })
    }

    @Test func keepsTheSelectionByPathAndDropsItWhenTheFileLeavesTheList() async throws {
        let repo = try repoWithChanges()
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { model.files.count == 4 && model.loaded != nil })
        model.selection = model.files.first { $0.path == "src/c.ts" }
        #expect(await eventually { newText(model) == "new src/c.ts\n" })

        try repo.write("a.ts", "old\n")
        #expect(await eventually { paths(model) == ["src/b.ts", "src/c.ts", "src/auth/d.ts"] })
        #expect(model.selection?.path == "src/c.ts")
        #expect(newText(model) == "new src/c.ts\n")

        try repo.write("src/c.ts", "old\n")
        #expect(await eventually { model.selection == nil })
        #expect(model.loaded == nil)
    }

    @Test func staysQuietWhenARefreshChangesNothing() async throws {
        let repo = try repoWithChanges()
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            loads.withLock { $0 += 1 }
            return try await client.load(file, since: base)
        }
        var updates = 0
        model.onUpdate = { updates += 1 }
        model.start()
        #expect(await eventually { newText(model) != nil })
        try await Task.sleep(for: .seconds(1))
        let loadsBefore = loads.withLock { $0 }
        let updatesBefore = updates
        // Same content again: the event arrives, the file is reloaded, nothing visible changes.
        try repo.write("a.ts", "new a.ts\n")
        #expect(await eventually { loads.withLock { $0 } > loadsBefore })
        try await Task.sleep(for: .milliseconds(300))
        #expect(updates == updatesBefore)
    }

    @Test func readingTheRepositoryDoesNotTriggerAnotherRefresh() async throws {
        let repo = try repoWithChanges()
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            loads.withLock { $0 += 1 }
            return try await client.load(file, since: base)
        }
        model.start()
        #expect(await eventually { newText(model) != nil })
        try await Task.sleep(for: .seconds(1))
        let settled = loads.withLock { $0 }
        try await Task.sleep(for: .seconds(1.5))
        #expect(loads.withLock { $0 } == settled)
    }

    @Test func failedLoadOfTheSelectedFileIsKeptApartFromTheListError() async throws {
        let repo = try repoWithChanges()
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            if file.path == "src/b.ts" { throw GitError(message: "cannot read b") }
            return try await client.load(file, since: base)
        }
        model.start()
        #expect(await eventually { newText(model) != nil })
        model.selection = model.files.first { $0.path == "src/b.ts" }
        #expect(await eventually { model.selectionFailure == "cannot read b" })
        #expect(model.errorMessage == nil)
        #expect(model.displayedError == "cannot read b")

        model.selection = model.files.first { $0.path == "src/c.ts" }
        #expect(model.selectionFailure == nil)
        #expect(model.displayedError == nil)
        #expect(await eventually { newText(model) == "new src/c.ts\n" })
        #expect(model.displayedError == nil)
    }

    @Test func failedListRefreshDoesNotTouchTheLoadOfTheSelectedFile() async throws {
        let repo = try repoWithChanges()
        let hold = Hold()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            if file.path == "src/c.ts" {
                entered.withLock { $0 = true }
                await hold.wait()
                return .message("loaded c")
            }
            return try await client.load(file, since: base)
        }
        model.start()
        #expect(await eventually { newText(model) != nil })
        model.selection = model.files.first { $0.path == "src/c.ts" }
        #expect(await eventually { entered.withLock { $0 } })
        try FileManager.default.removeItem(at: repo.url(".git/objects"))
        try repo.write("trigger.ts")
        #expect(await eventually { model.errorMessage != nil })
        #expect(model.selectionFailure == nil)
        await hold.release()
        #expect(await eventually { model.loaded == .message("loaded c") })
        #expect(model.selectionFailure == nil)
        #expect(model.errorMessage != nil)
    }

    @Test func aLateLoadNeverOverwritesANewerSelection() async throws {
        let repo = try repoWithChanges()
        let hold = Hold()
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            let result = try await client.load(file, since: base)
            if file.path == "a.ts" { await hold.wait() }
            return result
        }
        model.start()
        #expect(await eventually { model.files.count == 4 })
        #expect(model.selection?.path == "a.ts")
        model.selection = model.files.first { $0.path == "src/b.ts" }
        #expect(await eventually { newText(model) == "new src/b.ts\n" })
        await hold.release()
        try await Task.sleep(for: .milliseconds(300))
        #expect(newText(model) == "new src/b.ts\n")
        #expect(model.selection?.path == "src/b.ts")
    }

    @Test func aLateLoadNeverOverwritesANewerBaseline() async throws {
        let repo = try repoWithChanges()
        let firstHead = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        let hold = Hold()
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            let result = try await client.load(file, since: base)
            if base == firstHead { await hold.wait() }
            return result
        }
        model.baseline = .sinceOpened
        var changed = false
        var staleShown = false
        model.onUpdate = {
            if changed, case .diff(let diff)? = model.loaded, diff.old.text == "old\n" { staleShown = true }
        }
        model.start()
        #expect(await eventually { model.files.count == 4 })
        try repo.commitAll()
        try repo.write("a.ts", "again\n")
        changed = true
        model.baseline = .uncommitted
        await hold.release()
        #expect(await eventually { paths(model) == ["a.ts"] && newText(model) == "again\n" })
        #expect(!staleShown)
        if case .diff(let diff)? = model.loaded { #expect(diff.old.text == "new a.ts\n") }
    }

    @Test func sinceOpenedKeepsFilesAfterACommit() async throws {
        let repo = try repoWithChanges()
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { model.files.count == 4 && model.loaded != nil })
        model.baseline = .sinceOpened
        try repo.commitAll()
        try repo.write("e.ts")
        #expect(await eventually { paths(model).contains("e.ts") })
        #expect(model.files.count == 5)
        model.baseline = .uncommitted
        #expect(await eventually { paths(model) == ["e.ts"] })
    }

    @Test func keepsTheOldListWhenGitFails() async throws {
        let repo = try repoWithChanges()
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { model.files.count == 4 })
        try FileManager.default.removeItem(at: repo.url(".git/objects"))
        try repo.write("trigger.ts")
        #expect(await eventually { model.errorMessage != nil })
        #expect(model.files.count == 4)
    }

    @Test func stopDuringTheFirstRefreshLeavesNoWatcher() async throws {
        let repo = try repoWithChanges()
        let model = makeModel(repo)
        model.beforeFirstHead = { model.stop() }
        model.start()
        try await Task.sleep(for: .seconds(1))
        #expect(!model.isWatching)
        #expect(model.files.isEmpty)
    }

    @Test func changesInsideIgnoredFoldersDoNotRefresh() async throws {
        let repo = try TemporaryRepo()
        try repo.write(".gitignore", "dist/\n")
        try repo.write("dist/tracked.js", "one\n")
        try repo.write("a.ts", "old\n")
        try repo.git("add", "-A")
        try repo.git("add", "-f", "dist/tracked.js")
        try repo.git("commit", "-q", "-m", "initial")
        try repo.write("a.ts", "new\n")
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            loads.withLock { $0 += 1 }
            return try await client.load(file, since: base)
        }
        model.start()
        #expect(await eventually { newText(model) == "new\n" })
        try await Task.sleep(for: .seconds(1))
        let settled = loads.withLock { $0 }

        for round in 0..<20 {
            try repo.write("dist/bundle\(round % 4).js", "round \(round)\n")
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(loads.withLock { $0 } == settled)

        // A tracked file inside the ignored folder is a real change.
        try repo.write("dist/tracked.js", "two\n")
        #expect(await eventually { paths(model).contains("dist/tracked.js") })
        // So is a new file outside it, even in the same batch as ignored ones.
        try repo.write("dist/other.js")
        try repo.write("b.ts")
        #expect(await eventually { paths(model).contains("b.ts") })
    }

    @Test func releasesTheModelAndItsWatcher() async throws {
        let repo = try repoWithChanges()
        var model: ProjectModel? = makeModel(repo)
        weak let weakModel = model
        model?.start()
        #expect(await eventually { model?.files.count == 4 && model?.isWatching == true })
        weak let weakWatcher = model?.watcher
        #expect(weakWatcher != nil)
        model = nil
        #expect(await eventually { weakModel == nil })
        #expect(await eventually { weakWatcher == nil })
    }
}
