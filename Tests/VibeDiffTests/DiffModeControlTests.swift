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
