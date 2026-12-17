import Foundation
import Testing
@testable import VibeDiffCore

/// Opening search results and comparing with the commit at opening, through the model.
@Suite(.serialized) @MainActor struct OpenFileTests {
    private func makeModel(_ repo: TemporaryRepo) -> ProjectModel {
        ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in
            try await client.load(file, since: base)
        }
    }

    private func diff(_ model: ProjectModel) -> FileDiff? {
        if case .diff(let diff)? = model.loaded { return diff }
        return nil
    }

    private func text(_ model: ProjectModel) -> String? { diff(model)?.new.text }
    private func paths(_ model: ProjectModel) -> [String] { model.files.map(\.path) }

    /// `a.ts` changed, `b.ts` and `src/c.ts` not.
    private func open(changing: Bool = true) async throws -> (TemporaryRepo, ProjectModel) {
        let repo = try TemporaryRepo()
        for path in ["a.ts", "b.ts", "src/c.ts"] { try repo.write(path, "one\ntwo\nthree\n") }
        try repo.commitAll()
        if changing { try repo.write("a.ts", "one\nchanged\nthree\n") }
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { model.isWatching && (!changing || model.loaded != nil) })
        return (repo, model)
    }

    @Test func aChangedFileIsSelectedInTheList() async throws {
        let (repo, model) = try await open()
        try repo.write("b.ts", "one\n")
        #expect(await eventually { paths(model) == ["a.ts", "b.ts"] })
        model.open(path: "b.ts", line: 1)
        #expect(model.selection == model.files[1])
        #expect(model.lineRequest?.path == "b.ts" && model.lineRequest?.line == 1)
        #expect(await eventually { text(model) == "one\n" })
        #expect(diff(model)?.hunks.isEmpty == false)
    }

    @Test func anUnchangedFileOpensWithoutHunksOutsideTheList() async throws {
        let (repo, model) = try await open()
        defer { withExtendedLifetime(repo) {} }
        model.open(path: "src/c.ts", line: 3)
        #expect(model.selection == ChangedFile(path: "src/c.ts", status: .unchanged))
        #expect(await eventually { text(model) == "one\ntwo\nthree\n" })
        #expect(diff(model)?.hunks == [] && paths(model) == ["a.ts"])
    }

    @Test func everyRequestIsItsOwnAndASelectionEndsIt() async throws {
        let (repo, model) = try await open()
        defer { withExtendedLifetime(repo) {} }
        var updates = 0
        model.onUpdate = { updates += 1 }
        model.open(path: "a.ts", line: 2)
        let first = model.lineRequest
        #expect(updates == 1 && model.loaded != nil)
        model.open(path: "a.ts", line: 2)
        #expect(model.lineRequest != first && updates == 2)
        // Choosing the file that is already selected ends the request too, without loading it again.
        model.selection = model.files[0]
        #expect(model.lineRequest == nil && updates == 3 && model.loaded != nil)
        model.selection = model.files[0]
        #expect(updates == 3)
    }

    @Test func aFileOutsideTheListFollowsEditsAndEntersTheList() async throws {
        let (repo, model) = try await open()
        model.open(path: "b.ts", line: 2)
        #expect(await eventually { text(model) != nil })
        // Another change refreshes the list and leaves the open file alone.
        try repo.write("new.ts")
        #expect(await eventually { paths(model) == ["a.ts", "new.ts"] })
        #expect(model.selection?.path == "b.ts" && diff(model)?.hunks == [])

        try repo.write("b.ts", "one\ntwo\nTHREE\n")
        #expect(await eventually { diff(model)?.hunks.count == 1 })
        #expect(model.selection == ChangedFile(path: "b.ts", status: .modified) && paths(model).contains("b.ts"))
        // It was opened from a search, so it stays when it leaves the list again.
        try repo.write("b.ts", "one\ntwo\nthree\n")
        #expect(await eventually { diff(model)?.hunks == [] && model.selection?.status == .unchanged })
        #expect(paths(model) == ["a.ts", "new.ts"])
    }

    @Test func aFileOfTheListThatWasOpenedStaysWhenItLeavesTheList() async throws {
        let (repo, model) = try await open()
        model.open(path: "a.ts", line: 2)
        #expect(await eventually { text(model) == "one\nchanged\nthree\n" })
        try repo.commitAll()
        #expect(await eventually { model.selection == ChangedFile(path: "a.ts", status: .unchanged) && diff(model)?.hunks == [] })
        #expect(text(model) == "one\nchanged\nthree\n" && paths(model).isEmpty)

        // The same when only the baseline changes.
        model.baseline = .sinceOpened
        #expect(await eventually { model.selection?.status == .modified && diff(model)?.hunks.count == 1 })
        model.baseline = .uncommitted
        #expect(await eventually { model.selection?.status == .unchanged && diff(model)?.hunks == [] })
        // Chosen in the list it is a normal selection, which goes with its row.
        model.baseline = .sinceOpened
        #expect(await eventually { paths(model) == ["a.ts"] })
        model.selection = model.files[0]
        model.baseline = .uncommitted
        #expect(await eventually { model.selection == nil && paths(model).isEmpty })
    }

    @Test func anOpenedFileStaysWhenTheOtherBaselineFails() async throws {
        let (repo, model) = try await open()
        model.open(path: "a.ts", line: 2)
        #expect(await eventually { text(model) != nil })
        try repo.git("commit", "-q", "--amend", "-m", "rewritten")
        try repo.git("reflog", "expire", "--expire=now", "--all")
        try repo.git("gc", "-q", "--prune=now")
        model.baseline = .sinceOpened
        #expect(await eventually { model.errorMessage != nil && model.files.isEmpty && diff(model)?.hunks == [] })
        #expect(model.selection == ChangedFile(path: "a.ts", status: .unchanged) && text(model) == "one\nchanged\nthree\n")
    }

    @Test func theFirstChangeDoesNotReplaceAnOpenedFile() async throws {
        let (repo, model) = try await open(changing: false)
        model.open(path: "b.ts", line: 2)
        #expect(await eventually { text(model) != nil })
        try repo.write("a.ts", "changed\n")
        #expect(await eventually { paths(model) == ["a.ts"] })
        #expect(model.selection?.path == "b.ts")
        model.selection = model.files[0]
        #expect(await eventually { text(model) == "changed\n" })
    }

    @Test func aFileThatIsGoneSaysSo() async throws {
        let (repo, model) = try await open()
        // Deleted and committed: it is in no list.
        try repo.git("rm", "-q", "b.ts")
        try repo.git("commit", "-q", "-m", "remove", "--", "b.ts")
        #expect(await eventually { paths(model) == ["a.ts"] })
        model.open(path: "b.ts", line: 1)
        #expect(await eventually { model.loaded == .message("This file no longer exists.") })
        #expect(model.displayedError == nil)

        model.open(path: "src/c.ts", line: 1)
        #expect(await eventually { text(model) != nil })
        try repo.git("rm", "-q", "-r", "src")
        try repo.git("commit", "-q", "-m", "remove", "--", "src")
        #expect(await eventually { model.loaded == .message("This file no longer exists.") })
        #expect(model.selection?.path == "src/c.ts")
    }

    @Test func anOpenedFileThatIsDeletedAndThenCommittedIsStillExplained() async throws {
        let (repo, model) = try await open()
        model.open(path: "b.ts", line: 1)
        #expect(await eventually { text(model) != nil })
        try repo.git("rm", "-q", "b.ts")
        #expect(await eventually { model.selection?.status == .deleted })
        try repo.git("commit", "-q", "-m", "remove", "--", "b.ts")
        #expect(await eventually { model.loaded == .message("This file no longer exists.") })
        #expect(model.selection?.path == "b.ts" && paths(model) == ["a.ts"])
    }

    @Test func aFileDeletedBetweenSearchAndOpeningShowsItsDeletion() async throws {
        let (repo, model) = try await open()
        let found = try await model.search("three")
        #expect(found.contains { $0.path == "b.ts" })
        try repo.remove("b.ts")
        model.open(path: "b.ts", line: 3)
        #expect(await eventually { model.selection?.status == .deleted && diff(model)?.old.count == 3 && diff(model)?.new.count == 0 })
    }

    @Test func largeBinaryAndEmptyFilesOutsideTheList() async throws {
        let repo = try TemporaryRepo()
        try repo.write("big.txt", String(repeating: "0123456789abcde\n", count: 140_000))
        try repo.write("a.bin", "x\u{0}y")
        try repo.write("empty.txt", "")
        try repo.commitAll()
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { model.isWatching })
        model.open(path: "big.txt", line: 1)
        #expect(await eventually { model.loaded == .message("File is too large to show (2.2 MB)") })
        model.open(path: "a.bin", line: 1)
        #expect(await eventually { model.loaded == .message("Binary file") })
        model.open(path: "empty.txt", line: 1)
        #expect(await eventually { diff(model)?.new.count == 0 })
    }

    @Test func searchNeedsARepository() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vibediff-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ProjectModel(folder: folder)
        model.start()
        #expect(await eventually { model.errorMessage != nil })
        await #expect(throws: GitError(message: ProjectModel.notARepositoryMessage)) { try await model.search("a") }
    }

    // MARK: Baseline

    @Test func withoutCommitsBothBaselinesListEveryFile() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        try repo.git("add", "a.ts")
        try repo.write("b.ts", "two\n")
        let model = makeModel(repo)
        model.start()
        #expect(await eventually { paths(model) == ["a.ts", "b.ts"] })
        #expect(model.openedRevision == .noCommits && !model.hasCommitsSinceOpened)
        model.baseline = .sinceOpened
        #expect(await eventually { text(model) == "one\n" })
        try repo.commitAll()
        try repo.write("c.ts")
        #expect(await eventually { paths(model) == ["a.ts", "b.ts", "c.ts"] })
        model.baseline = .uncommitted
        #expect(await eventually { paths(model) == ["c.ts"] && model.hasCommitsSinceOpened })
    }

    @Test func aRewrittenHeadWorksWithBothBaselines() async throws {
        let (repo, model) = try await open()
        let opened = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(model.openedRevision == .commit(opened) && !model.hasCommitsSinceOpened)
        try repo.git("add", "-A")
        try repo.git("commit", "-q", "--amend", "-m", "rewritten")
        #expect(await eventually { paths(model).isEmpty && model.hasCommitsSinceOpened })
        model.baseline = .sinceOpened
        #expect(await eventually { paths(model) == ["a.ts"] && text(model) == "one\nchanged\nthree\n" })
        model.baseline = .uncommitted
        #expect(await eventually { paths(model).isEmpty })
        // Back at the commit of opening there is nothing to point to.
        try repo.git("reset", "-q", "--hard", opened)
        #expect(await eventually { !model.hasCommitsSinceOpened })
    }

    @Test func aVanishedCommitIsExplainedAndUncommittedGoesOn() async throws {
        let (repo, model) = try await open()
        let opened = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git("commit", "-q", "--amend", "-m", "rewritten")
        try repo.git("reflog", "expire", "--expire=now", "--all")
        try repo.git("gc", "-q", "--prune=now")
        #expect(try repo.git("cat-file", "-t", opened, allowFailure: true).isEmpty)
        model.baseline = .sinceOpened
        let message = "The commit from when this project was opened (\(opened.prefix(7))) is no longer in the repository. Choose Uncommitted to go on."
        #expect(await eventually { model.errorMessage == message })
        // A list that belongs to the other baseline would be wrong here.
        #expect(model.files.isEmpty && model.selection == nil)
        model.baseline = .uncommitted
        #expect(await eventually { paths(model) == ["a.ts"] && model.errorMessage == nil && text(model) != nil })
    }

    @Test func anOpenedFileStaysWhenTheBaselineChanges() async throws {
        let (repo, model) = try await open()
        defer { withExtendedLifetime(repo) {} }
        model.open(path: "b.ts", line: 2)
        #expect(await eventually { text(model) != nil })
        model.baseline = .sinceOpened
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.selection?.path == "b.ts" && text(model) == "one\ntwo\nthree\n")
    }
}
