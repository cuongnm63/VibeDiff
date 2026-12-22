import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct ExtendSelectionTests {
    private func opened(mode: DiffMode) async -> CodeFixture {
        let body = (0..<40).map { "  step\($0)();\n" }.joined(), fixture = CodeFixture()
        func text(_ last: String) -> String { "function run() {\n\(body)  \(last)(1 + 2);\n}\n" }
        fixture.controller.mode = mode
        fixture.show(FileDiff(old: TextLines(text("old")), new: TextLines(text("fresh")), hunks: [Hunk(old: 41..<42, new: 41..<42)]), path: "a.ts")
        #expect(await waitUntil { fixture.controller.syntax.newTree != nil && !fixture.codeView.rows.isEmpty })
        return fixture
    }

    @Test(arguments: DiffMode.allCases) func growsAndShrinks(mode: DiffMode) async throws {
        let fixture = await opened(mode: mode), view = fixture.codeView
        view.selectionSide = .new
        let row = try #require(view.rows.lastIndex { $0.newLine == 41 })
        view.setSelection(from: .init(row: row, utf16Offset: 9), to: .init(row: row, utf16Offset: 9))
        var seen: [String] = []
        for _ in 0..<4 {
            view.extendSelection(nil)
            seen.append(view.selectedString)
        }
        #expect(seen == ["1", "1 + 2", "(1 + 2)", "fresh(1 + 2)"])
        view.shrinkSelection(nil)
        #expect(view.selectedString == "(1 + 2)")
        // The function begins in a fold, which opens.
        for _ in 0..<8 { view.extendSelection(nil) }
        #expect(view.rows.contains { $0.newLine == 0 } && view.ordered?.0.utf16Offset == 0 && view.selectedString.hasPrefix("function run() {\n  step0();"))
        while !fixture.controller.selectionSteps.isEmpty { view.shrinkSelection(nil) }
        #expect(!view.hasSelection && view.caretLine?.key.line == 41 && view.caretLine?.utf16Offset == 9)
    }

    @Test(arguments: [DiffMode.unified, .split]) func growsInRemovedLines(mode: DiffMode) async throws {
        let fixture = await opened(mode: mode), view = fixture.codeView
        view.selectionSide = .old
        let row = try #require(view.rows.firstIndex { $0.isChange && $0.oldLine == 41 })
        view.setSelection(from: .init(row: row, utf16Offset: 9), to: .init(row: row, utf16Offset: 9))
        for _ in 0..<4 { view.extendSelection(nil) }
        #expect(view.ordered?.0 == .init(row: row, utf16Offset: 2) && view.ordered?.1 == .init(row: row, utf16Offset: 12))
        for _ in 0..<8 { view.extendSelection(nil) }
        #expect(view.ordered.map { view.rows[$0.0.row].oldLine } == 0 && view.ordered.map { view.rows[$0.1.row].oldLine } == 42)
        while !fixture.controller.selectionSteps.isEmpty { view.shrinkSelection(nil) }
        #expect(!view.hasSelection && view.head.map { view.rows[$0.row].oldLine } == 41)
    }

    @Test func anotherSelectionBeginsAnew() async {
        let fixture = await opened(mode: .full), view = fixture.codeView
        view.setSelection(from: .init(row: 1, utf16Offset: 3), to: .init(row: 1, utf16Offset: 3))
        view.extendSelection(nil)
        #expect(view.selectedString == "step0" && fixture.controller.selectionSteps.count == 1)
        view.setSelection(from: .init(row: 2, utf16Offset: 3), to: .init(row: 2, utf16Offset: 3))
        view.shrinkSelection(nil)
        #expect(!view.hasSelection)
        view.extendSelection(nil)
        #expect(view.selectedString == "step1" && fixture.controller.selectionSteps.count == 1)
    }

    @Test func theKeys() {
        let items = MainMenu.make(recent: NSMenu()).items.compactMap(\.submenu).flatMap(\.items)
        func keys(_ title: String) -> String? { items.first { $0.title == title }.map { "\($0.keyEquivalentModifierMask.contains(.option) ? "o" : "")\($0.keyEquivalent)" } }
        #expect(keys("Extend Selection") == "w" && keys("Shrink Selection") == "ow" && keys("Close Tab") == "W" && keys("Close Window") == "")
    }
}
