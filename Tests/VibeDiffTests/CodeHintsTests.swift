import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct CodeHintsTests {
    private func show(_ fixture: CodeFixture, lines count: Int, changed: Int, mode: DiffMode = .full) {
        func text(_ word: String) -> String { (0..<count).map { $0 == changed ? "  \(word) \($0)\n" : "  line \($0)\n" }.joined() }
        fixture.controller.mode = mode
        fixture.show(FileDiff(old: TextLines(text("old")), new: TextLines(text("new")), hunks: [Hunk(old: changed..<(changed + 1), new: changed..<(changed + 1))]), path: "a.txt")
        fixture.window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Where a row is in the window.
    private func place(_ row: Int, _ view: CodeView) -> CGFloat { view.top(ofRow: row) - view.visibleRect.minY }

    private func click(_ row: Int, _ fixture: CodeFixture) {
        let view = fixture.codeView
        let y = view.top(ofRow: row) + view.lineHeight / 2
        fixture.click(view.convert(NSPoint(x: view.textOrigin + 30, y: y), to: nil))
    }

    @Test func theTextAtTheTopStaysWhenTheNumbersArrive() {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 400, changed: 5)
        view.scrollToRow(100, offset: 7)
        view.usageHints = [0: "1 usage", 20: "2 usages", 105: "3 usages"]
        #expect(view.gapRows == [0, 20, 105] && view.firstVisibleRow == 100 && view.firstVisibleOffset == 7)
        #expect(place(105, view) == 5 * view.lineHeight - 7 + CodeView.gapHeight)
        view.usageHints = [20: "2 usages"]
        #expect(view.gapRows == [20] && view.firstVisibleRow == 100 && view.firstVisibleOffset == 7)
        // At the start of the file the first gap is in view.
        view.scrollToRow(0)
        view.usageHints = [0: "2 usages"]
        #expect(view.visibleRect.minY == 0 && view.top(ofRow: 0) == CodeView.gapHeight && view.usageHint(0, in: view.columns[0]) != nil)
    }

    @Test(arguments: DiffMode.allCases) func everyPointStillFindsItsRow(mode: DiffMode) throws {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 60, changed: 30, mode: mode)
        let height = view.top(ofRow: view.rows.count)
        view.usageHints = [28: "1 usage", 29: "2 usages", 30: "3 usages", 32: "4 usages"]
        #expect(view.gapRows.count == 4 && view.top(ofRow: view.rows.count) == height + 4 * CodeView.gapHeight)
        for index in view.rows.indices {
            #expect(view.row(atY: view.top(ofRow: index)) == index && view.row(atY: view.top(ofRow: index) + view.lineHeight - 0.1) == index)
            #expect(view.row(atY: view.top(ofRow: index) - 1) == (view.gap(above: index) > 0 ? index : index - 1))
            #expect(view.position(atY: view.y(ofRow: Double(index) + 0.5)) == Double(index) + 0.5)
        }
        let row = try #require(view.rows.lastIndex { $0.newLine == 30 }), column = view.columns.last!
        let hint = try #require(view.usageHint(row, in: column))
        // Above the first letter of the line, not at its left edge.
        #expect(hint.area.maxY == view.top(ofRow: row) && hint.area.minX >= column.textOrigin + 2 * view.charWidth - 0.5)
        #expect(view.spot(at: NSPoint(x: hint.area.midX, y: hint.area.midY)) == .usages(line: 30, area: hint.area))
        #expect(mode != .split || view.usageHint(row, in: view.columns[0]) == nil)
    }

    @Test(arguments: DiffMode.allCases) func whoWroteTheLineStandsBehindIt(mode: DiffMode) throws {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 60, changed: 30, mode: mode)
        var asked: [Int] = []
        view.onClickLine = { asked.append($0.line) }
        let row = view.rows.lastIndex { $0.newLine == 30 }!, column = view.columns.last!, key = CodeView.LineKey(side: .new, line: 30)
        view.selectionSide = .new
        view.moveCaret(toRow: row)
        #expect(asked.isEmpty)
        view.caretStopped()
        #expect(asked == [30] && view.note(row, in: column) == nil)
        let height = view.frame.height
        view.showNote(.init(text: "Someone", commit: "c"), for: key)
        let note = try #require(view.note(row, in: column))
        #expect(note.area.minY == view.top(ofRow: row) && view.frame.height == height)
        #expect(note.area.minX > column.textOrigin + view.displayLine(row, in: column.side)!.width && note.icon.maxX < note.area.maxX)
        #expect(view.spot(at: NSPoint(x: note.area.midX, y: note.area.midY)) == .commit("c"))
        #expect(view.rows.indices.filter { view.note($0, in: column) != nil } == [row] && (mode != .split || view.note(row, in: view.columns[0]) == nil))
        // A new version of the file says it no more.
        show(fixture, lines: 61, changed: 30, mode: mode)
        #expect(view.lineNote == nil)
    }

    @Test func onlyTheLineWithTheCaretSaysIt() {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 60, changed: 5)
        view.scrollToRow(0)
        click(3, fixture)
        view.showNote(.init(text: "Someone"), for: .init(side: .new, line: 3))
        #expect(view.note(3, in: view.columns[0]) != nil)
        fixture.key(125)
        #expect(view.lineNote == nil && view.clickedLine?.key.line == 4)
        // An answer for a line that was left is dropped.
        view.showNote(.init(text: "Late"), for: .init(side: .new, line: 3))
        #expect(view.lineNote == nil)
        // It stands behind what a closed block shows.
        view.showNote(.init(text: "Someone"), for: .init(side: .new, line: 4))
        view.show(view.diff!, rows: view.layout.all, mode: .full, hiding: [5..<8])
        #expect(view.note(4, in: view.columns[0])!.area.minX > view.lineEnd(4, in: view.columns[0])!.maxX)
    }

    @Test func aClosedBlockTakesTheGapsAlong() {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 60, changed: 30)
        view.usageHints = [12: "1 usage", 25: "1 usage"]
        let rows = view.layout.all, diff = view.diff!
        view.show(diff, rows: rows, mode: .full, hiding: [5..<8])
        #expect(view.gapRows == [9, 22])
        view.show(diff, rows: rows, mode: .full, hiding: [10..<20])
        #expect(view.gapRows == [15])
        view.show(diff, rows: rows, mode: .full)
        #expect(view.gapRows == [12, 25])
    }

    @Test func aNewFunctionDoesNotHideTheOtherNumbers() async throws {
        let counter = UsageCounter(), gate = Gate()
        counter.find = { definitions, _, _ in
            await gate.wait()
            return definitions.map { _ in var usages = CodeUsages(); usages.count = 2; return usages }
        }
        func tree(_ text: String) throws -> SyntaxTree { try #require(SyntaxTree(TextLines(text), language: .typescript)) }
        await gate.open()
        counter.show(try tree("function a() {}\nfunction b() {}\n"), path: "a.ts")
        #expect(await waitUntil { counter.hints == [0: "2 usages", 1: "2 usages"] })
        await gate.close()
        counter.show(try tree("function a() {}\nfunction c() {}\nfunction b() {}\n"), path: "a.ts")
        #expect(counter.hints == [0: "2 usages", 2: "2 usages"])
        await gate.open()
        #expect(await waitUntil { counter.hints.count == 3 })
    }
}

private actor Gate {
    private var isOpen = false
    func open() { isOpen = true }
    func close() { isOpen = false }
    func wait() async { while !isOpen, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
}
