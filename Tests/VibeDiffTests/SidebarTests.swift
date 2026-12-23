import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct SidebarTests {
    private func names(_ list: SidebarListController) -> [String] { list.list.rows.map(\.name) }

    private func clickRow(_ list: SidebarListController, _ name: String) throws {
        let row = try #require(list.list.rows.first { $0.name == name })
        if row.isFolder { list.list.onToggle(row.id) } else { list.list.onOpen(row) }
    }

    @Test func iconsSwitchTheListAndHideIt() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["src/a.txt": [3]])
        let controller = fixture.open(command: nil)
        let strip = controller.strip
        #expect(await waitUntil { controller.model.files.count == 1 })
        #expect(strip.buttons[.changes]?.state == .on && strip.scriptsButton.isHidden)
        click(try #require(strip.buttons[.files]))
        #expect(controller.sidebar.shown == .files && strip.buttons[.files]?.state == .on && strip.buttons[.changes]?.state == .off)
        #expect(controller.sidebar.changes.view.isHidden && controller.model.showsAllFiles)
        click(try #require(strip.buttons[.files]))
        #expect(await waitUntil { controller.split.changesItem.isCollapsed })
        #expect(strip.buttons[.files]?.state == .off && !controller.model.showsAllFiles && controller.model.fileTree == nil)
        click(try #require(strip.buttons[.changes]))
        #expect(!controller.split.changesItem.isCollapsed && controller.sidebar.shown == .changes)
        // The next window starts with the list chosen last.
        click(try #require(strip.buttons[.files]))
        #expect(fixture.open(command: nil).sidebar.shown == .files)
    }

    @Test func theScriptsAreBelowTheList() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("package.json", #"{"scripts": {"dev": "x"}}"#)
        fixture.makeRepo(changing: ["src/a.txt": [3]])
        let controller = fixture.open(command: nil), sidebar = controller.sidebar, strip = controller.strip
        #expect(await waitUntil { sidebar.areScriptsShown && sidebar.scripts.parent === sidebar })
        func share() -> CGFloat {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            return sidebar.scripts.view.frame.height / sidebar.view.frame.height
        }
        #expect(abs(share() - 0.3) < 0.02 && sidebar.shown == .changes && !sidebar.changes.view.isHidden && strip.scriptsButton.state == .on && strip.buttons[.changes]?.state == .on)
        // Another list leaves them, and their icon only hides them.
        click(try #require(strip.buttons[.files]))
        #expect(sidebar.shown == .files && sidebar.scripts.parent === sidebar && !sidebar.scripts.view.isHidden)
        click(strip.scriptsButton)
        #expect(sidebar.scripts.parent == nil && strip.scriptsButton.state == .off && !controller.split.changesItem.isCollapsed && sidebar.shown == .files)
        #expect(await waitUntil { abs(sidebar.files.view.frame.height - sidebar.view.frame.height) < 1 })
        #expect(!fixture.open(command: nil).sidebar.showsScripts)
        controller.showScriptList(nil)
        #expect(controller.window?.firstResponder === sidebar.scripts.list.table && abs(share() - 0.3) < 0.02)
    }

    @Test func longNamesScrollSideways() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let long = String(repeating: "a-very-long-name-", count: 8) + "W.ts"
        fixture.makeRepo(changing: [long: [3], "b.ts": [3]])
        let controller = fixture.open(command: nil), list = controller.changes.list
        #expect(await waitUntil { list.rows.count == 2 })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let cell = try #require(list.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TreeCell), name = try #require(cell.textField)
        cell.layoutSubtreeIfNeeded()
        #expect(list.table.frame.width > list.scrollView.contentView.bounds.width + 100 && name.frame.width >= name.cell!.cellSize.width)
        // Choosing another row moves nothing sideways.
        list.scrollView.contentView.scroll(to: NSPoint(x: 60, y: 0))
        list.select("b.ts", revealing: true)
        #expect(list.scrollView.contentView.bounds.minX == 60)
        let tab = try #require(controller.fileTabs.bar.tabs.first)
        #expect(tab.item.title == long && tab.frame.width >= name.intrinsicContentSize.width)
        // With short names there is nothing to scroll.
        fixture.git(["checkout", "-q", "--", long])
        #expect(await waitUntil { list.rows.count == 1 })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(list.table.frame.width <= list.scrollView.contentView.bounds.width + 1)
    }

    @Test func theFileListKeepsItsPlaceAndFindsTheOpenFile() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        for index in 0..<120 { fixture.write(String(format: "f%03d.txt", index), "x\n") }
        fixture.makeRepo(changing: ["src/a.txt": [3]])
        let controller = fixture.open(command: nil)
        let files = controller.sidebar.files
        #expect(await waitUntil { controller.model.selection?.path == "src/a.txt" })
        // From its icon, which leaves the folders as they are.
        controller.showSidebar(.files)
        #expect(await waitUntil { files.list.rows.count == 122 })
        #expect(files.list.selectedRow == nil)
        // The open file is found as soon as its folder is open.
        try clickRow(files, "src")
        #expect(files.list.selectedRow?.id == "src/a.txt")

        try clickRow(files, "f060.txt")
        #expect(files.list.selectedRow?.name == "f060.txt")
        let clip = files.list.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 900))
        files.list.scrollView.reflectScrolledClipView(clip)
        controller.showChanges(nil)
        #expect(controller.model.fileTree == nil)
        controller.showSidebar(.files)
        #expect(await waitUntil { controller.model.fileTree != nil })
        await pump(0.2)
        #expect(clip.bounds.minY == 900 && files.list.selectedRow?.name == "f060.txt")
    }

    @Test func openingAFolderMakesOnlyItsRows() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        for folder in ["a", "b", "c"] { for index in 0..<3 { fixture.write("\(folder)/\(index).txt", "x\n") } }
        fixture.makeRepo(changing: ["z.txt": [3]])
        let controller = fixture.open(command: nil), files = controller.sidebar.files, table = files.list.table
        controller.showSidebar(.files)
        #expect(await waitUntil { Array(names(files).dropFirst()) == ["a", "b", "c", "z.txt"] })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        func cell(_ row: Int) -> TreeCell? { table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TreeCell }
        let last = try #require(cell(4)), first = try #require(cell(2))
        files.list.select("z.txt", revealing: false)
        files.list.onToggle("b/")
        #expect(Array(names(files).dropFirst()) == ["a", "b", "0.txt", "1.txt", "2.txt", "c", "z.txt"] && table.numberOfRows == 8)
        // The others are the same views, further down, and the folder itself shows that it is open.
        #expect(cell(7) === last && cell(2) === first && files.list.selectedRow?.name == "z.txt" && (0..<8).map { cell($0)?.textField?.stringValue } == names(files))
        files.list.onToggle("a/")
        files.list.onToggle("b/")
        #expect((1..<8).map { cell($0)?.textField?.stringValue } == ["a", "0.txt", "1.txt", "2.txt", "b", "c", "z.txt"] && files.list.selectedRow?.name == "z.txt")
    }

    @Test func theFileTreeOpensFoldersAndFiles() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("src/deep/same.txt", "same\n")
        fixture.makeRepo(changing: ["src/a.txt": [3], "gone.txt": [1]])
        try FileManager.default.removeItem(at: fixture.folder.appendingPathComponent("gone.txt"))
        let controller = fixture.open(command: nil)
        let files = controller.sidebar.files
        controller.showFiles(nil)
        #expect(await waitUntil { names(files) == [fixture.folder.lastPathComponent, "src"] })
        #expect(files.list.rows[0].id == TreeRow.rootID && files.list.rows.allSatisfy(\.isMarked))
        try clickRow(files, "src")
        try clickRow(files, "deep")
        #expect(Array(names(files).dropFirst()) == ["src", "deep", "same.txt", "a.txt"])
        #expect(files.list.rows.map(\.depth) == [0, 1, 2, 3, 2] && files.list.rows[4].mark == .modified)

        try clickRow(files, "a.txt")
        #expect(await waitUntil { controller.code.headerPath == "src/a.txt" && controller.code.isShowingCode })
        #expect(controller.code.mode == .unified)
        try clickRow(files, "same.txt")
        #expect(await waitUntil { controller.code.headerPath == "src/deep/same.txt" && controller.code.isShowingCode })
        #expect(controller.code.mode == .full && controller.code.codeView.markedLine == nil)
        #expect(files.list.selectedRow?.name == "same.txt")
        // It stays on screen when something else changes.
        fixture.write("new.txt", "x\n")
        #expect(await waitUntil { names(files).contains("new.txt") })
        #expect(controller.code.headerPath == "src/deep/same.txt")

        // A changed file that is committed is still a file: it stays too.
        try clickRow(files, "a.txt")
        #expect(await waitUntil { controller.code.headerPath == "src/a.txt" && controller.code.isShowingCode })
        fixture.git(["add", "-A"])
        fixture.git(["commit", "-q", "-m", "done"])
        #expect(await waitUntil { controller.model.files.isEmpty && controller.model.selection?.status == .unchanged })
        #expect(controller.code.headerPath == "src/a.txt" && controller.code.isShowingCode)

        // Once it is deleted there is nothing to stay for, and the other tab takes its place.
        fixture.git(["rm", "-q", "src/a.txt"])
        fixture.git(["commit", "-q", "-m", "gone"])
        #expect(await waitUntil { controller.fileTabs.tabs.map(\.path) == ["src/deep/same.txt"] && controller.model.selection?.path == "src/deep/same.txt" })

        // Open folders are remembered for the project.
        let second = fixture.open(command: nil)
        #expect(await waitUntil { names(second.sidebar.files).contains("same.txt") })
    }
}
