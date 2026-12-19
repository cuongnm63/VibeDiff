import AppKit
import Testing
@testable import VibeDiff

/// Sends real key events to a list, as its window does.
@MainActor
func press(_ list: FilterListView, _ characters: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: list.window?.windowNumber ?? 0,
                                 context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    list.keyDown(with: event)
}

@MainActor
func type(_ list: FilterListView, _ text: String) { for character in text { press(list, String(character)) } }

@Suite(.serialized) @MainActor
struct FilterListTests {
    private func makeList() -> FilterListView {
        let list = FilterListView(twoLines: false, label: "Test")
        list.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        list.emptyText = "Empty"
        list.rows = [.init(id: "1", title: "coffee-shop", detail: "~/Work", isCurrent: true), .init(id: "2", title: "tea-house", detail: "~/coffee"),
                     .init(id: "3", title: "Dự án", detail: "~/Work")]
        return list
    }

    @Test func typingFiltersAtOnceAndDeletingWidensAgain() {
        let list = makeList()
        #expect(list.acceptsFirstResponder && list.shown.map(\.id) == ["1", "2", "3"])
        type(list, "cof")
        #expect(list.typed == "cof" && list.shown.map(\.id) == ["1", "2"] && list.selected?.id == "1")
        type(list, " h")
        #expect(list.shown.map(\.id) == ["1", "2"])
        type(list, "ouse")
        #expect(list.shown.map(\.id) == ["2"])
        press(list, "\u{7F}", code: 51)
        #expect(list.typed == "cof hous")
        press(list, "\u{7F}", code: 51, .option)
        #expect(list.typed.isEmpty && list.shown.count == 3)
        type(list, "du an")
        #expect(list.shown.map(\.id) == ["3"])
    }

    @Test func returnGoesToAnotherEntryThanTheCurrentOne() {
        let list = makeList()
        var chosen: [String] = []
        list.onChoose = { chosen.append($0.id) }
        press(list, "\r", code: 36)
        press(list, "\u{F701}", code: 125, [.numericPad, .function])
        press(list, "\u{F701}", code: 125, [.numericPad, .function])
        press(list, "\r", code: 36)
        press(list, "\u{F700}", code: 126, [.numericPad, .function])
        press(list, "\u{F700}", code: 126, [.numericPad, .function])
        press(list, "\r", code: 36)
        #expect(chosen == ["2", "3", "1"])
    }

    @Test func escapeClearsFirstAndThenCloses() {
        let list = makeList()
        var cancelled = 0
        list.onCancel = { cancelled += 1 }
        type(list, "zzz")
        #expect(list.shown.isEmpty && list.selected == nil)
        press(list, "\r", code: 36)
        press(list, "\u{1B}", code: 53)
        #expect(list.typed.isEmpty && cancelled == 0 && list.shown.count == 3)
        press(list, "\u{1B}", code: 53)
        #expect(cancelled == 1)
    }

    @Test func newRowsKeepTheSelectionAndTheFilter() {
        let list = makeList()
        type(list, "o")
        press(list, "\u{F701}", code: 125, [.numericPad, .function])
        let id = list.selected?.id
        list.rows.insert(.init(id: "0", title: "another"), at: 0)
        #expect(list.typed == "o" && list.selected?.id == id && list.shown.count == 4)
    }

    @Test func editCommandsStayInTheList() {
        let list = makeList()
        // Not the shared one, which tests of other suites wait on.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("tea\n", forType: .string)
        for action in [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:))] {
            #expect(list.responds(to: action))
        }
        list.paste(from: pasteboard)
        #expect(list.typed == "tea" && list.shown.map(\.id) == ["2"])
    }

    @Test func theSelectionLeavesAnEntryThatTurnsOutToBeGone() {
        let list = makeList()
        #expect(list.selected?.id == "2")
        list.rows[1].isMissing = true
        #expect(list.selected?.id == "3")
    }

    @Test func aMissingEntryCanOnlyBeRemoved() throws {
        let list = makeList()
        var chosen = 0, removed: [String] = []
        list.onChoose = { _ in chosen += 1 }
        list.onRemove = { removed.append($0.id) }
        list.rows = [.init(id: "gone", title: "gone", isMissing: true)]
        press(list, "\r", code: 36)
        #expect(chosen == 0)
        let cell = try #require(list.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FilterListCell)
        #expect(!cell.removeButton.isHidden)
        click(cell.removeButton)
        #expect(removed == ["gone"])
    }
}
