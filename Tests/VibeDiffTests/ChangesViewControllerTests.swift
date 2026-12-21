import AppKit
import Foundation
import Testing
@testable import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized)
struct ChangesViewControllerTests {
    private func git(_ arguments: [String], in directory: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Test User", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys where key.hasPrefix("GIT_") { environment[key] = nil }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    private func write(_ path: String, _ text: String = "x\n", in folder: URL) {
        let url = folder.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A repository with one modified, one added and one renamed file, in the fixture's folder.
    private func makeChanges(in folder: URL) {
        git(["init", "-q", "-b", "main"], in: folder)
        for path in ["a.ts", "src/b.ts", "src/old.ts"] { write(path, in: folder) }
        git(["add", "-A"], in: folder)
        git(["commit", "-q", "-m", "initial"], in: folder)
        write("a.ts", "y\n", in: folder)
        write("src/new.ts", in: folder)
        git(["mv", "src/old.ts", "src/moved.ts"], in: folder)
    }

    private func descendants<T: NSView>(of view: NSView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(of: $0, type) }
    }

    private func labels(_ controller: ProjectWindowController) -> [NSTextField] {
        descendants(of: controller.changes.view, NSTextField.self)
    }

    private func label(_ controller: ProjectWindowController, _ text: String) -> NSTextField? {
        labels(controller).first { $0.stringValue == text }
    }

    private func table(_ controller: ProjectWindowController) -> NSTableView {
        descendants(of: controller.changes.view, NSTableView.self)[0]
    }

    private func cell(_ table: NSTableView, _ row: Int) -> NSView? {
        table.delegate?.tableView?(table, viewFor: table.tableColumns[0], row: row)
    }

    private func texts(_ view: NSView?) -> [String] {
        view.map { descendants(of: $0, NSTextField.self).map(\.stringValue) } ?? []
    }

    @Test func leavesOutWhatGitDoesNotKnowAndWhatEditorsKeep() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.ts": [3], "gone.ts": [], ".idea/workspace.xml": [1], "web/.vscode/settings.json": [1]])
        fixture.write("new.ts", "new\n")
        fixture.write("added.ts", "added\n")
        fixture.write(".vscode/launch.json", "{}\n")
        fixture.git(["add", "added.ts"])
        fixture.git(["rm", "-q", "gone.ts"])
        let controller = fixture.open(command: nil), list = controller.changes.list
        #expect(await waitUntil { list.rows.map(\.name) == ["a.ts", "added.ts", "gone.ts"] })
        #expect(list.rows.compactMap(\.mark) == [.modified, .added, .deleted] && controller.model.unversioned.map(\.path) == ["new.ts"])
        // Added to git from the files, it is there.
        controller.showSidebar(.files)
        let files = controller.sidebar.files.list
        #expect(await waitUntil { files.rows.first { $0.id == "new.ts" }?.mark == .untracked })
        let add = controller.fileMenu(for: files.rows.filter { $0.id == "new.ts" })?.items.first { $0.title == "Git Add" }
        controller.model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"] }
        (add?.representedObject as? MenuAction)?.choose(nil)
        controller.showChanges(nil)
        #expect(await waitUntil { list.rows.count == 4 })
    }

    @Test func showsATreeWithColorsAndTooltips() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        makeChanges(in: fixture.folder)
        let controller = fixture.open(command: nil)
        let table = table(controller)
        #expect(await waitUntil { table.numberOfRows == 4 })

        #expect(controller.changes.sourceControl.toolTip(forSegment: 0) == "Uncommitted: 3 files")
        #expect(label(controller, "No changes")?.isHidden == true)
        #expect(texts(cell(table, 0)) == ["src", "2"])
        #expect(texts(cell(table, 1)) == ["moved.ts", ""])
        #expect(texts(cell(table, 2)) == ["new.ts", ""])
        #expect(texts(cell(table, 3)) == ["a.ts", ""])
        #expect(cell(table, 3)?.toolTip == "a.ts\nModified")
        #expect(cell(table, 1)?.toolTip == "src/old.ts \u{2192} src/moved.ts\nRenamed")

        let name = descendants(of: cell(table, 2)!, NSTextField.self).first { $0.stringValue == "new.ts" }
        #expect(name?.textColor == Theme.untrackedFile)
        #expect(name?.lineBreakMode == .byTruncatingMiddle)
    }

    @Test func filesCanBeOneList() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        makeChanges(in: fixture.folder)
        let controller = fixture.open(command: nil), changes = controller.changes, list = changes.list
        #expect(await waitUntil { list.rows.count == 4 && changes.layoutControl.selected == 1 })
        click(changes.layoutControl.buttons[0])
        #expect(list.rows.map(\.name) == ["a.ts", "moved.ts", "new.ts"] && list.rows.map(\.trailing) == ["", "src", "src"])
        #expect(fixture.storage.read("VibeDiff.changesAsList") as? Bool == true && changes.layoutControl.selected == 0)
        click(changes.layoutControl.buttons[1])
        #expect(list.rows.count == 4 && list.rows[0].isFolder)
    }

    @Test func theLastCommitStaysForTheReview() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.ts": [3], "b.ts": [1]])
        let controller = fixture.open(command: nil), changes = controller.changes, list = changes.list
        #expect(await waitUntil { list.rows.map(\.name) == ["a.ts", "b.ts"] && changes.lastCommit != nil })
        let first = changes.lastCommit
        changes.show(.lastCommit)
        #expect(await waitUntil { list.rows.map(\.name) == ["a.ts", "b.ts"] && list.rows.allSatisfy { $0.mark == .added } })
        // A file of it shows what the commit did, and nothing there changes the disk.
        list.onOpen(list.rows[0])
        #expect(controller.model.selection?.revision?.commit == first?.id && controller.model.selection?.path == "a.ts")
        #expect(controller.pastFileMenu(for: [list.rows[0]])?.items.map(\.title) == ["Show in Finder", "Copy Path"])
        // After a commit it lists that one.
        changes.show(.uncommitted)
        fixture.git(["commit", "-q", "-am", "Change a"])
        #expect(await waitUntil { changes.lastCommit?.subject == "Change a" && changes.lastFiles.map(\.path) == ["a.ts", "b.ts"] })
        #expect(await waitUntil { changes.sourceControl.toolTip(forSegment: 0) == "Uncommitted: 0 files" && changes.sourceControl.toolTip(forSegment: 1)?.hasPrefix("Last Commit: 2 files\nChange a") == true })
        // Committing here shows it at once.
        changes.committed("")
        #expect(changes.source == .lastCommit && changes.sourceControl.selectedSegment == 1)
    }

    @Test func foldersCloseAndOpenAgainForTheSelectedFile() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        makeChanges(in: fixture.folder)
        let controller = fixture.open(command: nil)
        let table = table(controller)
        #expect(await waitUntil { table.numberOfRows == 4 && table.selectedRow == 1 })
        #expect(controller.model.selection?.path == "src/moved.ts")
        let keyboard = Keyboard(controller)
        controller.showChanges(nil)
        func arrow(_ character: String, _ code: UInt16) { keyboard.press(character, code: code, []) }
        // Left goes to the folder, then closes it; the file stays on screen.
        arrow("\u{F702}", 123)
        #expect(table.selectedRow == 0)
        arrow("\u{F702}", 123)
        #expect(table.numberOfRows == 2 && table.selectedRow == 0 && controller.model.selection?.path == "src/moved.ts")
        write("b.ts", in: fixture.folder)
        #expect(await waitUntil { table.numberOfRows == 3 })
        #expect(table.selectedRow == 0)
        controller.model.selection = controller.model.files.first { $0.path == "src/new.ts" }
        #expect(table.numberOfRows == 5 && table.selectedRow == 2)
    }

    @Test func clickingARowSelectsTheFileInTheModel() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        makeChanges(in: fixture.folder)
        let controller = fixture.open(command: nil)
        let table = table(controller)
        #expect(await waitUntil { table.numberOfRows == 4 && controller.model.loaded != nil })
        table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        #expect(controller.model.selection?.path == "a.ts")
        controller.model.selection = controller.model.files.first { $0.path == "src/new.ts" }
        #expect(table.selectedRow == 2)
    }

    @Test func noChangesIsShownForACleanRepository() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        git(["init", "-q", "-b", "main"], in: fixture.folder)
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { label(controller, "No changes")?.isHidden == false })
        #expect(controller.changes.sourceControl.toolTip(forSegment: 0) == "Uncommitted: 0 files")
    }

    @Test func folderThatIsNotARepositoryComesAliveAfterGitInit() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let message = ProjectModel.notARepositoryMessage
        #expect(await waitUntil { label(controller, message)?.isHidden == false })
        #expect(label(controller, "No changes")?.isHidden == true)

        git(["init", "-q", "-b", "main"], in: fixture.folder)
        write("a.ts", in: fixture.folder)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(await waitUntil { controller.model.files.map(\.path) == ["a.ts"] })
        #expect(label(controller, message) == nil)
        // And from now on it follows changes by itself.
        write("b.ts", in: fixture.folder)
        #expect(await waitUntil { controller.model.files.count == 2 })
    }

    @Test func errorIsShownAboveTheKeptList() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        makeChanges(in: fixture.folder)
        let controller = fixture.open(command: nil)
        let table = table(controller)
        #expect(await waitUntil { table.numberOfRows == 4 })
        try? FileManager.default.removeItem(at: fixture.folder.appendingPathComponent(".git/objects"))
        write("trigger.ts", in: fixture.folder)
        #expect(await waitUntil { controller.model.errorMessage != nil })
        let message = controller.model.errorMessage ?? ""
        #expect(await waitUntil { label(controller, message)?.isHidden == false })
        #expect(table.numberOfRows == 4)
    }

    @Test func updatesKeepTheScrollPositionAndSkipUnchangedRows() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        git(["init", "-q", "-b", "main"], in: fixture.folder)
        for index in 0..<80 { write("src/file\(String(format: "%02d", index)).ts", in: fixture.folder) }
        let controller = fixture.open(command: nil)
        let table = table(controller)
        #expect(await waitUntil { table.numberOfRows == 81 })
        let scroll = descendants(of: controller.changes.view, NSScrollView.self)[0]
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 600))
        scroll.reflectScrolledClipView(scroll.contentView)
        let before = scroll.contentView.bounds.origin.y
        #expect(before > 0)

        write("src/zzz.ts", in: fixture.folder)
        #expect(await waitUntil { table.numberOfRows == 82 })
        #expect(scroll.contentView.bounds.origin.y == before)

        // Only the selected file's content changes: the rows are not rebuilt.
        let row = table.view(atColumn: 0, row: 1, makeIfNecessary: true)
        let loadedBefore = controller.model.loaded
        write("src/file00.ts", "changed\n", in: fixture.folder)
        #expect(await waitUntil { controller.model.loaded != loadedBefore })
        #expect(table.view(atColumn: 0, row: 1, makeIfNecessary: true) === row)
    }

    @Test func closingTheWindowStopsAndReleasesTheModel() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        makeChanges(in: fixture.folder)
        var controller: ProjectWindowController? = fixture.open(command: nil)
        let model = controller!.model
        weak let weakModel = model
        weak let weakChanges = controller!.changes
        #expect(await waitUntil { model.isWatching && model.files.count == 3 })

        controller!.window?.close()
        #expect(!model.isWatching)
        fixture.forget(controller!)
        controller = nil
        #expect(await waitUntil { weakChanges == nil })
        // `model` above is the only reference left.
        #expect(weakModel != nil)
        write("late.ts", in: fixture.folder)
        await pump(1)
        #expect(!model.isWatching)
        #expect(model.files.count == 3)
    }
}
