import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct CommitPaneTests {
    private func opened(_ fixture: WindowFixture) async -> ProjectWindowController {
        fixture.makeRepo(changing: ["src/a.ts": [3], "src/b.ts": [3], "c.ts": [3]])
        fixture.write("new.ts", "new\n")
        fixture.showsUnversioned = true
        let controller = fixture.open(command: nil)
        controller.model.switchEnvironment = {
            ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
             "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]
        }
        #expect(await waitUntil { controller.model.files.count == 4 && controller.model.isWatching })
        return controller
    }

    private func boxes(_ controller: ProjectWindowController) -> [String: NSControl.StateValue?] {
        Dictionary(uniqueKeysWithValues: controller.changes.list.rows.map { ($0.id, $0.check) })
    }

    private func pressCommit(_ controller: ProjectWindowController) { #expect(Keyboard(controller).press("k", code: 40, .command)) }

    @Test func commitsTheCheckedFiles() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        let changes = controller.changes, pane = changes.commitView
        controller.showFiles(nil)
        pressCommit(controller)
        #expect(controller.sidebar.shown == .changes && controller.window?.firstResponder === pane.textView && pane.window != nil)
        // Git does not know the new file yet, so it waits for a click.
        #expect(boxes(controller) == ["src/": .on, "src/a.ts": .on, "src/b.ts": .on, "c.ts": .on, "new.ts": .off])
        #expect(pane.allBox.title == "3 of 4 files" && pane.allBox.state == .mixed && !pane.commitButton.isEnabled)

        // The box changes nothing else; the name shows the diff.
        let selection = controller.model.selection
        let list = changes.list, row = try #require(list.rows.firstIndex { $0.id == "src/a.ts" })
        let cell = try #require(list.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TreeCell)
        click(cell.checkBox)
        #expect(boxes(controller)["src/a.ts"] == .off && boxes(controller)["src/"] == .mixed && controller.model.selection == selection)
        list.onOpen(try #require(list.rows.first { $0.id == "src/b.ts" }))
        #expect(await waitUntil { controller.model.loaded != nil && controller.model.selection?.path == "src/b.ts" })

        pane.textView.insertText("Change two", replacementRange: pane.textView.selectedRange())
        #expect(pane.commitButton.isEnabled && pane.pushButton.isEnabled)
        controller.window?.makeFirstResponder(pane.textView)
        Keyboard(controller).press("\r", code: 36, .command)
        #expect(await waitUntil { controller.model.files.map(\.path).sorted() == ["new.ts", "src/a.ts"] })
        #expect(await waitUntil { !changes.isCommitting && pane.message.isEmpty && pane.window == nil })
        #expect(boxes(controller).values.allSatisfy { $0 == nil })
    }

    @Test func foldersAndAllFilesHaveBoxes() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        pressCommit(controller)
        let changes = controller.changes
        changes.list.onCheck("src/")
        #expect(boxes(controller) == ["src/": .off, "src/a.ts": .off, "src/b.ts": .off, "c.ts": .on, "new.ts": .off])
        click(changes.commitView.allBox)
        #expect(changes.checkedFiles.count == 4 && changes.commitView.allBox.state == .on)
        click(changes.commitView.allBox)
        #expect(changes.checkedFiles.isEmpty && changes.commitView.allBox.state == .off)
        // Space checks, with the keyboard in the list.
        changes.list.select("c.ts", revealing: true)
        changes.focus()
        Keyboard(controller).press(" ", code: 49, [])
        #expect(changes.checkedFiles.map(\.path) == ["c.ts"])
    }

    @Test func escapeKeepsTheMessageAndTheChoices() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        pressCommit(controller)
        let changes = controller.changes
        changes.commitView.textView.insertText("Half a", replacementRange: NSRange(location: 0, length: 0))
        changes.list.onCheck("new.ts")
        changes.commitView.focus()
        Keyboard(controller).escape()
        #expect(!changes.isCommitting && controller.window?.firstResponder === changes.list.table)
        pressCommit(controller)
        #expect(changes.commitView.message == "Half a" && changes.checkedFiles.count == 4)
        // The commits since opening are not what a commit would take.
        controller.setBaseline(.sinceOpened)
        #expect(await waitUntil { !changes.isCommitting })
        pressCommit(controller)
        #expect(controller.model.baseline == .uncommitted && changes.isCommitting)
    }

    @Test func saysWhyItCouldNotCommit() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        let hook = fixture.folder.appendingPathComponent(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho no good\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        pressCommit(controller)
        let pane = controller.changes.commitView
        pane.textView.insertText("Try", replacementRange: NSRange(location: 0, length: 0))
        click(pane.commitButton)
        #expect(await waitUntil { controller.window?.attachedSheet != nil })
        #expect(pane.message == "Try" && controller.changes.isCommitting && controller.model.files.count == 4)
    }

    @Test func withoutChangesThereIsNothingToOpen() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.txt": []])
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.model.hasList })
        pressCommit(controller)
        #expect(controller.branchButton.name == "Nothing to commit" && !controller.changes.isCommitting)
    }
}
