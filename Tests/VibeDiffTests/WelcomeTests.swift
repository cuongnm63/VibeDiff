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

    private func pressReturn(_ window: NSWindow) {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
    }

    @Test func aGroupIsMadeOfProjectsAndNewFolders() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let folder = try TemporaryFolder(), recent = RecentProjects(storage: MemoryStorage())
        for name in ["shop", "tea"] { recent.note(URL(fileURLWithPath: "/no-such-folder/" + name)) }
        recent.setGroup("Home", of: "/no-such-folder/tea")
        let welcome = WelcomeWindowController(recent: recent), window = try #require(welcome.window)
        window.animationBehavior = .none
        welcome.showWindow(nil)
        defer { window.close() }
        func sheet() -> GroupSheet? { window.attachedSheet?.contentViewController as? GroupSheet }
        func type(_ name: String, _ sheet: GroupSheet) {
            sheet.nameField.stringValue = name
            sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        func names() -> [String] { welcome.list.shown.map { String(repeating: " ", count: $0.depth) + $0.title } }

        click(welcome.groupButton)
        #expect(await waitUntil { sheet() != nil })
        let first = try #require(sheet()), path = RecentProjects.path(folder.url)
        #expect(first.list.rows.map(\.name) == ["tea", "shop"] && first.list.rows[0].trailing.hasPrefix("in \u{201C}Home\u{201D}") && !first.confirmButton.isEnabled)
        type("Work", first)
        #expect(!first.confirmButton.isEnabled)
        // A folder that was never opened is in the list and checked at once; twice, it is there once.
        first.chooseFolders = { $1([folder.url]) }
        click(first.addButton)
        click(first.addButton)
        #expect(first.list.rows.map(\.id) == [path, "/no-such-folder/tea", "/no-such-folder/shop"] && first.checked == [path] && recent.entries.count == 2)
        first.list.onOpen(first.list.rows[2])
        #expect(first.confirmButton.isEnabled)
        click(first.confirmButton)
        #expect(await waitUntil { window.attachedSheet == nil })
        #expect(names() == ["Home", " tea", "Work", " " + folder.url.lastPathComponent, " shop"] && recent.entries[0].openedAt == nil)

        // Changed: another name, one project less and one that was in another group.
        let work = try #require(welcome.list.shown.first { $0.title == "Work" })
        try #require(welcome.list.contextMenu?(work).first { $0.title.hasPrefix("Edit") }).choose(nil)
        #expect(await waitUntil { sheet() != nil && sheet() !== first })
        let second = try #require(sheet())
        #expect(second.nameField.stringValue == "Work" && second.checked.count == 2)
        type("Job", second)
        second.list.onCheck("/no-such-folder/shop")
        second.list.onCheck("/no-such-folder/tea")
        pressReturn(try #require(window.attachedSheet))
        #expect(await waitUntil { window.attachedSheet == nil })
        #expect(recent.groups == [path: "Job", "/no-such-folder/tea": "Job"] && names().contains("shop") && !names().contains("Home"))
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
