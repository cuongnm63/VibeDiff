import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct DiffModeControlTests {
    @Test func noTwoMenuItemsShareAShortcut() {
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { item in [item] + (item.submenu.map(items) ?? []) } }
        let shortcuts = items(MainMenu.make(recent: NSMenu())).filter { !$0.keyEquivalent.isEmpty }.map { item -> String in
            let modifiers = item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift])
            return "\(modifiers.rawValue) \(item.keyEquivalent)"
        }
        #expect(Set(shortcuts).count == shortcuts.count)
        let command = NSEvent.ModifierFlags([.control, .command]).rawValue
        #expect(shortcuts.filter { $0.hasPrefix("\(command) ") } == ["p", "1", "2", "3", "b", "r"].map { "\(command) \($0)" })
    }

    @Test func functionKeysOpenTheDropdowns() {
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { item in [item] + (item.submenu.map(items) ?? []) } }
        let all = items(MainMenu.make(recent: NSMenu()))
        for (key, action) in [(NSF1FunctionKey, #selector(ProjectWindowController.switchProject(_:))), (NSF2FunctionKey, #selector(ProjectWindowController.switchBranch(_:)))] {
            let item = all.first { $0.keyEquivalent == String(Character(UnicodeScalar(key)!)) }
            #expect(item?.action == action && item?.keyEquivalentModifierMask == [])
        }
    }

    @Test func theKeyboardsAreaIsKnownAndHasTabsOfItsOwn() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.txt": [10]])
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.code.isShowingCode })
        controller.code.focus()
        #expect(controller.focusedArea == .code && !controller.stepInArea(1))
        controller.showSidePane(nil)
        controller.rightPane.newChat()
        let last = controller.chat
        #expect(controller.focusedArea == .chat && controller.stepInArea(1) && controller.chat !== last)
        controller.showChanges(nil)
        #expect(controller.focusedArea == .lists && controller.stepInArea(1) && controller.sidebar.shown == .files)
    }

    @Test func menuControlAndKeysAgree() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        fixture.makeRepo(changing: ["a.txt": [10, 40]])
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        #expect(await waitUntil { controller.code.isShowingCode && !controller.code.codeView.rows.isEmpty })
        let items = keyboard.modeItems
        #expect(items.map(\.title) == ["Unified", "Split", "Full File"])
        func state() -> [Bool] {
            items.map { item in
                #expect(controller.validateMenuItem(item))
                return item.state == .on
            }
        }
        #expect(state() == [true, false, false] && controller.modeControl.selected == .unified)

        keyboard.press("2", code: 19, [.control, .command])
        #expect(controller.code.codeView.mode == .split)
        #expect(state() == [false, true, false] && controller.modeControl.selected == .split)
        // The pane shortcuts on the same digits still do their own work, also from the terminal.
        keyboard.show(4)
        #expect(controller.terminal.hasFocus && controller.code.mode == .split)
        keyboard.press("3", code: 20, [.control, .command])
        #expect(controller.code.mode == .full && controller.terminal.hasFocus)

        click(controller.modeControl.buttons[0])
        #expect(controller.code.codeView.mode == .unified)
        #expect(state() == [true, false, false])
    }

    @Test func theControlIsAtTheEndOfTheTabs() {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let control = controller.modeControl, bar = controller.fileTabs.bar
        bar.layoutSubtreeIfNeeded()
        #expect(control.isDescendant(of: bar) && control.buttons.map(\.isOpen) == [true, false, false] && control.buttons.allSatisfy { $0.image != nil })
        #expect(abs(bar.convert(control.bounds, from: control).maxX - bar.bounds.maxX) < 12)
    }

    @Test func theAppBeginsWithTheWholeFileAndAClickGoesBackToIt() async {
        #expect(WindowLayoutStore(storage: MemoryStorage()).editorMode == .full)
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.editorMode = .full
        fixture.makeRepo(changing: ["a.txt": [10, 40]])
        let controller = fixture.open(command: nil), control = controller.modeControl, view = controller.code.codeView
        #expect(await waitUntil { view.rows.count == 60 })
        #expect(control.buttons.map(\.isHidden) == [false, false, true] && control.buttons.map(\.isOpen) == [false, false, true])
        #expect(view.changeMarks.map(\.rows) == [10..<11, 40..<41])
        click(control.buttons[1])
        #expect(view.mode == .split && WindowLayoutStore(storage: fixture.storage).diffMode == .split)
        click(control.buttons[1])
        #expect(view.mode == .full && WindowLayoutStore(storage: fixture.storage).diffMode == .split)
    }

    @Test func aMarkShowsWhatWasThere() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.editorMode = .full
        fixture.makeRepo(changing: ["a.txt": [10, 40]])
        let controller = fixture.open(command: nil), code = controller.code, view = code.codeView
        #expect(await waitUntil { view.changeMarks.count == 2 })
        let area = view.area(of: view.changeMarks[0])
        #expect(view.spot(at: NSPoint(x: area.midX, y: area.midY)) == .change(0) && view.spot(at: NSPoint(x: area.midX, y: area.maxY + 30)) == nil)
        view.onOpenChange?(0)
        func shown() -> ChangeViewController? { code.changePanel?.contentViewController as? ChangeViewController }
        let first = try #require(shown())
        #expect(first.titleLabel.stringValue == "Changed line 11" && first.countLabel.stringValue == "1 of 2" && !first.previousButton.isEnabled)
        #expect(first.codeView?.visibleText == "line 10\nchanged 10")
        click(first.nextButton)
        #expect(shown()?.titleLabel.stringValue == "Changed line 41" && view.markedChange == 40..<41 && view.isInView(40))
        // It stands at its lines, so it goes when they move.
        view.scrollTo(y: 0)
        #expect(shown() == nil)
        code.openChange(1)
        click(try #require(shown()).diffButton)
        #expect(view.mode == .unified && code.changePanel == nil && controller.modeControl.selected == .unified)
    }

    @Test func allChangesCanBeOpen() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.editorMode = .full
        fixture.makeRepo(changing: ["a.txt": [2, 5, 50]])
        let controller = fixture.open(command: nil), code = controller.code, view = code.codeView
        #expect(await waitUntil { view.changeMarks.count == 3 && !code.changesBox.isHidden })
        #expect(code.changesBox.state == .off && code.openChanges.isEmpty)
        view.scrollTo(y: 0)
        let focused = controller.window?.firstResponder, height = view.top(ofRow: 60)
        code.changesBox.state = .on
        click(code.changesBox)
        #expect(WindowLayoutStore(storage: fixture.storage).opensChanges && controller.window?.firstResponder === focused)
        let first = try #require(code.openChanges[0]), second = try #require(code.openChanges[1])
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(first.content.codeView?.visibleText == "line 2\nchanged 2")
        // Each covers no line.
        #expect(first.frame.minY >= view.top(ofRow: 2) + view.lineHeight && first.frame.maxY <= view.top(ofRow: 3) && second.frame.maxY <= view.top(ofRow: 6))
        #expect(view.top(ofRow: 60) == height + 3 * view.roomHeight(of: view.changeMarks[0]))
        click(second.content.nextButton)
        #expect(view.isInView(50) && view.markedChange == 50..<51 && code.openChanges[2] != nil && code.changePanel == nil)
        click(try #require(code.openChanges[2]).content.hideButton)
        #expect(code.openChanges[2] == nil && view.gap(above: 51) == 0)
        code.changesBox.state = .off
        click(code.changesBox)
        #expect(code.openChanges.isEmpty && view.top(ofRow: 60) == height && !WindowLayoutStore(storage: fixture.storage).opensChanges)
    }

    @Test func aClickAtTheRightEdgeGoesToAChange() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.editorMode = .full
        fixture.makeRepo(changing: ["a.txt": [2, 50]])
        let controller = fixture.open(command: nil), code = controller.code, view = code.codeView, ruler = code.ruler
        #expect(await waitUntil { view.changeMarks.count == 2 })
        view.scrollTo(y: 0)
        code.view.layoutSubtreeIfNeeded()
        ruler.update()
        let area = try #require(ruler.area(ofTick: 1)), spot = NSPoint(x: area.midX, y: area.midY), inWindow = ruler.convert(spot, to: nil)
        // Also beside the mark, and past what the divider takes.
        #expect(ruler.tick(at: NSPoint(x: 1, y: area.midY)) == 1 && area.maxX <= ruler.bounds.width - 3)
        let content = try #require(controller.window?.contentView)
        #expect(content.hitTest(content.superview!.convert(inWindow, from: nil)) === ruler)
        ruler.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: inWindow, modifierFlags: [], timestamp: 0, windowNumber: controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        #expect(view.isInView(50) && view.markedChange == 50..<51)
    }

    @Test func aChangeSaysWhereItIs() {
        #expect(ChangeViewController.title(Hunk(old: 4..<4, new: 4..<7)) == "Added lines 5\u{2013}7" && ChangeViewController.title(Hunk(old: 0..<1, new: 0..<1)) == "Changed line 1")
        #expect(ChangeViewController.title(Hunk(old: 4..<6, new: 4..<4)) == "Removed 2 lines after line 4" && ChangeViewController.title(Hunk(old: 0..<1, new: 0..<0)) == "Removed 1 line at the top")
    }

    @Test func newWindowsOpenInTheModeChosenLast() {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let first = fixture.open(command: nil)
        first.chooseMode(Keyboard(first).modeItems[2])
        let second = fixture.open(command: nil)
        #expect(second.code.mode == .full && second.modeControl.selected == .full)
    }

    @Test func theChoiceIsKeptInUserDefaults() throws {
        let name = "vibediff-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WindowLayoutStore(storage: defaults)
        #expect(store.diffMode == .unified)
        store.diffMode = .split
        #expect(defaults.string(forKey: "VibeDiff.diffMode") == "split")
        #expect(WindowLayoutStore(storage: defaults).diffMode == .split)
        defaults.set("sideways", forKey: "VibeDiff.diffMode")
        #expect(store.diffMode == .unified)
    }

    @Test func optionArrowsWalkThroughDeletionsInFullFileMode() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.git(["init", "-q", "-b", "main"])
        let lines = (0..<60).map { "line \($0)\n" }
        fixture.write("a.txt", lines.joined())
        fixture.write("b.txt", lines.joined())
        fixture.git(["add", "-A"])
        fixture.git(["commit", "-q", "-m", "initial"])
        fixture.write("a.txt", lines[..<20].joined() + lines[25...].joined())
        fixture.write("b.txt", lines[..<57].joined())
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        keyboard.press("3", code: 20, [.control, .command])
        let view = controller.code.codeView
        #expect(await waitUntil { view.rows.count == 55 })
        keyboard.show(7)
        keyboard.optionDown()
        #expect(view.markedChange == 20..<20)
        keyboard.optionDown()
        #expect(await waitUntil { controller.model.selection?.path == "b.txt" && view.markedChange == 57..<57 })
        keyboard.optionUp()
        #expect(await waitUntil { controller.model.selection?.path == "a.txt" && view.markedChange == 20..<20 })
    }
}
