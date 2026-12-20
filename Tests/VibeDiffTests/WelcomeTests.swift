import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct WelcomeTests {
    @Test func listsProjectsAndOpensTheChosenOne() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let folder = try TemporaryFolder()
        let recent = RecentProjects(storage: MemoryStorage())
        recent.note(URL(fileURLWithPath: "/no-such-folder/gone"))
        recent.note(folder.url)
        let welcome = WelcomeWindowController(recent: recent)
        welcome.window?.animationBehavior = .none
        var opened: [URL] = [], folders = 0, closed = 0
        welcome.onOpen = { opened += $0 }
        welcome.onOpenFolder = { folders += 1 }
        welcome.onClose = { closed += 1 }
        welcome.showWindow(nil)
        #expect(welcome.window?.firstResponder === welcome.list)
        #expect(welcome.list.rows.map(\.trailing).allSatisfy { !$0.isEmpty })
        #expect(await waitUntil { welcome.list.rows.last?.isMissing == true })
        // No row is marked before the pointer is there.
        #expect(welcome.list.selected == nil)
        welcome.list.hover(1)
        #expect(welcome.list.selected != nil)
        welcome.list.hover(-1)
        press(welcome.list, "\r", code: 36)
        #expect(opened.map(\.path) == [RecentProjects.path(folder.url)])
        click(welcome.openButton)
        #expect(folders == 1)
        welcome.list.onRemove?(welcome.list.rows[1])
        #expect(recent.entries.count == 1 && welcome.list.rows.count == 1)
        welcome.window?.close()
        #expect(closed == 1)
    }

    @Test func takesOnlyFoldersFromADrop() throws {
        let folder = try TemporaryFolder()
        let file = try folder.executable("file")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([folder.url as NSURL, file as NSURL])
        #expect(FolderDropView.folders(pasteboard).map(\.lastPathComponent) == [folder.url.lastPathComponent])
    }
}
