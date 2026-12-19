import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct CodeInlayTests {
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

    @Test func theClickedLineStaysUnderThePointer() {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 400, changed: 5)
        view.scrollToRow(100, offset: 7)
        var asked: [Int] = []
        view.onClickLine = { asked.append($0.line) }
        let before = place(110, view)
        click(110, fixture)
        // Nothing to say yet, so nothing moves.
        #expect(asked == [110] && view.inlayRow == nil && place(110, view) == before)
        view.showNote(.init(text: "Someone"), for: .init(side: .new, line: 110))
        #expect(view.inlayRow == 110 && place(110, view) == before && place(109, view) == before - view.lineHeight - CodeView.inlayHeight)
        // Another line, above and below; the gap goes with it.
        for row in [115, 104] {
            let before = place(row, view)
            click(row, fixture)
            #expect(view.inlayRow != row)
            view.showNote(.init(text: "Someone"), for: .init(side: .new, line: row))
            #expect(view.inlayRow == row && place(row, view) == before)
        }
        // An answer for a line that is not the last one any more is dropped.
        view.showNote(.init(text: "Late"), for: .init(side: .new, line: 110))
        #expect(view.inlayRow == 104 && view.lineNote?.text == "Someone")
        let kept = place(104, view)
        view.closeInlay()
        #expect(view.inlayRow == nil && place(104, view) == kept && view.firstVisibleOffset >= 0)
    }

    @Test func theFirstLineShowsItsGapToo() {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 400, changed: 5)
        view.usageHints = [0: "2 usages"]
        view.scrollToRow(0)
        click(0, fixture)
        #expect(view.inlayRow == 0 && view.visibleRect.minY == 0 && view.inlay(in: view.columns[0])?.usages != nil)
    }

    @Test(arguments: DiffMode.allCases) func everyPointStillFindsItsRow(mode: DiffMode) {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 60, changed: 30, mode: mode)
        let row = view.rows.lastIndex { $0.isChange }!
        view.selectionSide = .new
        let column: LineSide? = mode == .split ? .new : nil, height = view.top(ofRow: view.rows.count)
        let (side, line) = view.rows[row].line(in: column)!
        view.clicked(.init(key: .init(side: side, line: line), column: column))
        view.showNote(.init(text: "Someone", commit: "c"), for: .init(side: side, line: line))
        #expect(view.inlayRow == row && view.top(ofRow: view.rows.count) == height + CodeView.inlayHeight)
        for index in view.rows.indices {
            #expect(view.row(atY: view.top(ofRow: index)) == index && view.row(atY: view.top(ofRow: index) + view.lineHeight - 0.1) == index)
            #expect(view.position(atY: view.y(ofRow: Double(index) + 0.5)) == Double(index) + 0.5)
        }
        let gap = NSPoint(x: view.columns.last!.textMinX + 2, y: view.top(ofRow: row) - 5)
        #expect(view.row(atY: gap.y) == row)
        let note = view.inlay(in: view.columns.last!)!.note!.area
        // Above the first letter of the line, not at its left edge.
        #expect(view.spot(at: NSPoint(x: note.midX, y: note.midY)) == .commit("c") && view.inlay(in: view.columns.last!)!.icon!.minX >= view.columns.last!.textOrigin + 2 * view.charWidth - 0.5)
        #expect(mode != .split || view.inlay(in: view.columns[0]) == nil)
        // A new version of the file says it no more.
        show(fixture, lines: 61, changed: 30, mode: mode)
        #expect(view.inlayRow == nil && view.lineNote == nil)
    }

    @Test func aCollapsedBlockTakesTheGapAlong() {
        let fixture = CodeFixture(), view = fixture.codeView
        show(fixture, lines: 60, changed: 30)
        view.clicked(.init(key: .init(side: .new, line: 12), column: nil))
        view.showNote(.init(text: "Someone"), for: .init(side: .new, line: 12))
        let rows = view.layout.all, diff = view.diff!
        view.show(diff, rows: rows, mode: .full, hiding: [5..<8])
        #expect(view.inlayRow == 9)
        view.show(diff, rows: rows, mode: .full, hiding: [10..<20])
        #expect(view.inlayRow == nil)
        view.show(diff, rows: rows, mode: .full)
        #expect(view.inlayRow == 12)
    }
}
