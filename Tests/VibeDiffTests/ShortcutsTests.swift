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
        #expect(shortcuts.text(pull) == "\u{21E7}\u{2318}P" && shortcuts.text(#selector(ProjectWindowController.toggleTerminal(_:))) == "\u{21E7}\u{2318}J, \u{2325}3")
        for step in TutorialStep.all { #expect(step.keys.allSatisfy { shortcuts.entry($0.action, tag: $0.tag) != nil }, "\(step.title)") }
    }

    @Test func changesStayAndCanBeTakenBack() throws {
        let storage = MemoryStorage(), (shortcuts, menu) = shortcuts(storage), entry = try #require(shortcuts.entry(pull)), other = try #require(shortcuts.entry(commit))
        let button = NSButton()
        shortcuts.tip(button, "Pull", pull)
        #expect(button.toolTip == "Pull (\u{21E7}\u{2318}P)")
        // The keys of another action: that one has none then.
        shortcuts.set(Shortcut(key: "k", modifiers: .command), for: entry)
        #expect(entry.item.keyEquivalent == "k" && other.item.keyEquivalent.isEmpty && button.toolTip == "Pull (\u{2318}K)" && shortcuts.text(commit).isEmpty)
        #expect(menu.items.count == 9)

        let (again, _) = self.shortcuts(storage)
        #expect(again.text(pull) == "\u{2318}K" && again.text(commit).isEmpty && again.hasChanges)
        again.reset(try #require(again.entry(commit)))
        #expect(again.text(commit) == "\u{2318}K" && again.text(pull).isEmpty)
        again.resetAll()
        #expect(again.text(pull) == "\u{21E7}\u{2318}P" && !again.hasChanges && storage.read("VibeDiff.shortcuts") == nil)
    }

    @Test func theTutorialPointsAtOnePlaceAfterAnother() async throws {
        _ = MainMenu.make(recent: NSMenu())
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.ts": [3]])
        let project = fixture.open(command: nil)
        #expect(await waitUntil { project.model.hasList && project.model.loaded != nil })
        project.split.sideItem.isCollapsed = true
        let tutorial = Tutorial(project), places = TutorialStep.all
        tutorial.start()
        #expect(await waitUntil { tutorial.bubble.alphaValue == 1 } && tutorial.index == 0 && tutorial.bubble.backButton.isHidden)
        #expect(tutorial.area == TutorialStep.area(of: project.projectButton))
        var seen = [0]
        while tutorial.bubble.nextButton.title == "Next", seen.count < places.count {
            let last = tutorial.index
            click(tutorial.bubble.nextButton)
            let hasMoved = await waitUntil { tutorial.index != last }
            #expect(hasMoved)
            if !hasMoved { break }
            seen.append(tutorial.index)
            #expect(tutorial.area != nil, "\(places[tutorial.index].title)")
        }
        // There are no scripts here, and Linear is off.
        #expect(seen.map { places[$0].title } == places.map(\.title).filter { !["Scripts", "Issues"].contains($0) })
        #expect(!project.split.sideItem.isCollapsed)
        click(tutorial.bubble.nextButton)
        #expect(!tutorial.isOpen && project.split.sideItem.isCollapsed && !project.changes.isCommitting && project.modeControl.selected == .unified)
    }

    @Test func theBubbleStandsBesideItsPlace() {
        let room = NSRect(x: 0, y: 0, width: 1000, height: 700), size = NSSize(width: 340, height: 200)
        func place(_ area: NSRect) -> NSRect { NSRect(origin: Tutorial.place(size, beside: area, in: room), size: size) }
        #expect(place(NSRect(x: 80, y: 670, width: 120, height: 26)).maxY < 670)
        #expect(place(NSRect(x: 4, y: 300, width: 28, height: 28)).minX > 32)
        #expect(place(NSRect(x: 700, y: 0, width: 300, height: 650)).maxX < 700)
        for area in [NSRect(x: 970, y: 670, width: 26, height: 26), NSRect(x: 0, y: 0, width: 1000, height: 700)] { #expect(room.contains(place(area))) }
    }
}
