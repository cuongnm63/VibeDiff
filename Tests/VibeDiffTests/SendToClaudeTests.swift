import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore
import VibeDiffTestSupport

/// Code and files go into the input of Claude Code's terminal window, as mentions or as text.
@Suite(.serialized) @MainActor
struct SendToClaudeTests {
    private func opened() async throws -> ClaudeProbe {
        let probe = try ClaudeProbe()
        probe.fixture.makeRepo(changing: ["a.ts": [3], "src/b.ts": [20]])
        probe.controller.model.start()
        #expect(await waitUntil { probe.controller.model.files.count == 2 && probe.controller.code.isShowingCode && !probe.controller.code.isPreparing })
        return probe
    }

    private func show(_ path: String, _ probe: ClaudeProbe) async {
        probe.controller.openFile(path, line: nil)
        #expect(await waitUntil { probe.controller.code.headerPath == path && probe.controller.code.isShowingCode && !probe.controller.code.isPreparing })
    }

    /// Presses at the start of one row and lets go at the end of another.
    private func drag(_ view: CodeView, from first: Int, to last: Int) {
        func event(_ type: NSEvent.EventType, _ row: Int, _ x: CGFloat) -> NSEvent {
            let point = view.convert(NSPoint(x: x, y: (CGFloat(row) + 0.5) * view.lineHeight), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, first, view.textOrigin + 1))
        view.mouseDragged(with: event(.leftMouseDragged, last, view.textOrigin + 400))
        view.mouseUp(with: event(.leftMouseUp, last, view.textOrigin + 400))
    }

    @Test func aSelectionIsSentFromTheEditor() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        let view = probe.controller.code.codeView, button = view.sendButton
        let row = try #require(view.rows.firstIndex { $0.newLine == 5 })
        #expect(button.isHidden)
        drag(view, from: row, to: row + 1)
        #expect(!button.isHidden && button.superview === view && view.visibleRect.contains(button.frame))
        #expect(button.frame.minY >= CGFloat(row + 2) * view.lineHeight)
        click(button)
        #expect(button.isHidden && !probe.controller.split.sideItem.isCollapsed)
        #expect(await waitUntil { probe.input == "@a.ts#L6-7 " })
    }

    @Test func theKeyDoesWhatTheButtonDoes() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        let view = probe.controller.code.codeView
        drag(view, from: 1, to: 2)
        #expect(!view.sendButton.isHidden)
        probe.controller.code.focus()
        view.clearSelection()
        #expect(view.sendButton.isHidden)
        view.selectAll(nil)
        #expect(!view.sendButton.isHidden && view.visibleRect.contains(view.sendButton.frame))
        // With the chat hidden it opens.
        probe.controller.split.sideItem.isCollapsed = true
        #expect(probe.keyboard.press("k", code: 40, [.command, .option]))
        #expect(!probe.controller.split.sideItem.isCollapsed)
        #expect(await waitUntil { probe.input.hasPrefix("@a.ts#L1-") })
    }

    @Test func filesAreAddedFromTheirMenu() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        let list = probe.controller.changes.list
        probe.controller.split.sideItem.isCollapsed = true
        probe.controller.showChanges(nil)
        func add(_ path: String) throws {
            let item = try #require(list.onMenu(TreeRow(id: path, name: path))?.items.first { $0.title == "Add to Claude" })
            (item.representedObject as? MenuAction)?.choose(nil)
        }
        #expect(list.onMenu(TreeRow(id: "src/", name: "src", kind: .folder(isOpen: true)))?.items.first { $0.title == "Add to Claude" }?.isEnabled == false)
        try add("src/b.ts")
        try add("a.ts")
        // The list keeps the keyboard for the next one.
        #expect(!probe.controller.split.sideItem.isCollapsed && !probe.chat.hasFocus)
        #expect(await waitUntil { probe.input == "@src/b.ts @a.ts " })
    }

    @Test func aKeyAddsTheFile() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        probe.controller.split.sideItem.isCollapsed = true
        probe.controller.code.focus()
        #expect(probe.keyboard.press("s", code: 1, .command))
        #expect(!probe.controller.split.sideItem.isCollapsed && !probe.chat.hasFocus)
        // In a list, all files that are selected there.
        probe.controller.showChanges(nil)
        let list = probe.controller.changes.list
        list.table.selectAll(nil)
        probe.controller.window?.makeFirstResponder(list.table)
        #expect(probe.keyboard.press("s", code: 1, .command))
        #expect(await waitUntil { probe.input.hasPrefix("@a.ts @") && probe.input.contains("@src/b.ts ") && !probe.input.contains("@src/ ") })
    }

    @Test func oldAndNewLinesReadAsADiff() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 40, changed: [10]))
        let view = fixture.codeView
        let removed = view.rows.firstIndex(of: .removed(old: 10))!
        func select(_ first: Int, _ last: Int, offset: Int = 3) { view.setSelection(from: TextPosition(row: first, utf16Offset: 0), to: TextPosition(row: last, utf16Offset: offset)) }
        select(removed - 1, removed + 1)
        #expect(view.selectedCode == SelectedCode(lines: 10...11, isOld: false, text: "  line 9\n- line 10\n+ changed 10"))
        select(removed, removed, offset: 7)
        #expect(view.selectedCode == SelectedCode(lines: 11...11, isOld: true, text: "line 10"))
        // Up to the start of a line takes nothing of it.
        select(removed + 1, removed + 2, offset: 0)
        #expect(view.selectedCode?.lines == 11...11)
        select(0, 1)
        #expect(view.selectedCode?.text.hasPrefix("  \u{2026}\n") == true)
    }
}
