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
        #expect(strip.buttons[.changes]?.state == .on && strip.buttons[.scripts]?.isHidden == true)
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

    @Test func theFileTreeOpensFoldersAndFiles() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("src/deep/same.txt", "same\n")
        fixture.makeRepo(changing: ["src/a.txt": [3], "gone.txt": [1]])
        try FileManager.default.removeItem(at: fixture.folder.appendingPathComponent("gone.txt"))
        let controller = fixture.open(command: nil)
        let files = controller.sidebar.files
        controller.showFiles(nil)
        #expect(await waitUntil { names(files) == ["src"] })
        #expect(files.list.rows[0].isMarked)
        try clickRow(files, "src")
        try clickRow(files, "deep")
        #expect(names(files) == ["src", "deep", "same.txt", "a.txt"])
        #expect(files.list.rows.map(\.depth) == [0, 1, 2, 1] && files.list.rows[3].status == .modified)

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

        // Open folders are remembered for the project.
        let second = fixture.open(command: nil)
        #expect(await waitUntil { names(second.sidebar.files).contains("same.txt") })
    }
}
