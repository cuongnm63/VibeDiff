import AppKit
import Testing
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct ShortcutsTests {
    private func shortcuts(_ storage: MemoryStorage = MemoryStorage()) -> (Shortcuts, NSMenu) {
        let shortcuts = Shortcuts(), menu = MainMenu.build(recent: NSMenu())
        shortcuts.learn(menu)
        shortcuts.storage = storage
        return (shortcuts, menu)
    }

    private let pull = #selector(ProjectWindowController.pull(_:)), commit = #selector(ProjectWindowController.openCommit(_:))

    @Test func readsAsOnTheKeyboard() {
        #expect(Shortcut(key: "N", modifiers: [.command, .shift]).text == "\u{21E7}\u{2318}N")
        #expect(Shortcut(key: "}", modifiers: [.command, .shift]).text == "\u{21E7}\u{2318}]")
        #expect(Shortcut(key: String(Character(UnicodeScalar(NSF2FunctionKey)!)), modifiers: []).text == "F2")
        #expect(Shortcut(key: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), modifiers: .option).text == "\u{2325}\u{2193}")
        let some = Shortcut(key: " ", modifiers: [.control, .option])
        #expect(Shortcut(stored: some.stored) == some && Shortcut(stored: "") == nil)
        #expect(!Shortcut(key: "a", modifiers: .shift).isPossible && Shortcut(key: "a", modifiers: .control).isPossible)
    }

    @Test func everyActionHasKeysOfItsOwn() {
        let (shortcuts, _) = shortcuts(), used = shortcuts.entries.compactMap { shortcuts.shortcut(of: $0)?.text }
        #expect(Set(used).count == used.count && Set(shortcuts.entries.map(\.id)).count == shortcuts.entries.count)
        #expect(shortcuts.text(pull) == "\u{2318}P" && shortcuts.text(#selector(ProjectWindowController.toggleTerminal(_:))) == "\u{21E7}\u{2318}J, \u{2325}3")
        for step in TutorialStep.all { #expect(step.keys.allSatisfy { shortcuts.entry($0.action, tag: $0.tag) != nil }, "\(step.title)") }
    }

    @Test func changesStayAndCanBeTakenBack() throws {
        let storage = MemoryStorage(), (shortcuts, menu) = shortcuts(storage), entry = try #require(shortcuts.entry(pull)), other = try #require(shortcuts.entry(commit))
        let button = NSButton()
        shortcuts.tip(button, "Pull", pull)
        #expect(button.toolTip == "Pull (\u{2318}P)")
        // The keys of another action: that one has none then.
        shortcuts.set(Shortcut(key: "k", modifiers: .command), for: entry)
        #expect(entry.item.keyEquivalent == "k" && other.item.keyEquivalent.isEmpty && button.toolTip == "Pull (\u{2318}K)" && shortcuts.text(commit).isEmpty)
        #expect(menu.items.count == 9)

        let (again, _) = self.shortcuts(storage)
        #expect(again.text(pull) == "\u{2318}K" && again.text(commit).isEmpty && again.hasChanges)
        again.reset(try #require(again.entry(commit)))
        #expect(again.text(commit) == "\u{2318}K" && again.text(pull).isEmpty)
        again.resetAll()
        #expect(again.text(pull) == "\u{2318}P" && !again.hasChanges && storage.read("VibeDiff.shortcuts") == nil)
    }

    @Test func theTutorialGoesThroughAllSteps() {
        _ = MainMenu.make(recent: NSMenu())
        let tutorial = TutorialWindowController()
        var shown: [Selector] = []
        tutorial.onShow = { shown.append($0) }
        #expect(!tutorial.backButton.isEnabled && tutorial.nextButton.title == "Next")
        for _ in TutorialStep.all.dropFirst() {
            tutorial.showButton.performClick(nil)
            tutorial.nextButton.performClick(nil)
        }
        #expect(tutorial.index == TutorialStep.all.count - 1 && tutorial.nextButton.title == "Done" && shown == TutorialStep.all.dropLast().map(\.shows))
        #expect(TutorialStep.all.allSatisfy { ProjectWindowController.instancesRespond(to: $0.shows) })
    }
}
