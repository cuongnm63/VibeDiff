import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct CaretTests {
    private let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126, pageUp: UInt16 = 116, pageDown: UInt16 = 121, home: UInt16 = 115, end: UInt16 = 119

    private func show(_ lines: [String], mode: DiffMode = .full) -> CodeFixture {
        let fixture = CodeFixture()
        fixture.controller.mode = mode
        fixture.show(CodeFixture.sample(lines), path: "a.txt")
        fixture.codeView.forcedEmphasis = true
        fixture.codeView.moveCaret(toRow: 0)
        return fixture
    }

    private func head(_ fixture: CodeFixture) -> [Int] { fixture.codeView.head.map { [$0.row, $0.utf16Offset] } ?? [] }

    @Test func leftAndRightGoThroughTheText() {
        // A tab and a letter of several units are one step each.
        let fixture = show(["a\t\u{1F469}\u{200D}\u{1F4BB}b", "c"])
        var stops: [[Int]] = []
        for _ in 0..<6 { fixture.key(right); stops.append(head(fixture)) }
        #expect(stops == [[0, 1], [0, 2], [0, 7], [0, 8], [1, 0], [1, 1]])
        var back: [[Int]] = []
        for _ in 0..<6 { fixture.key(left); back.append(head(fixture)) }
        #expect(back == [[1, 0], [0, 8], [0, 7], [0, 2], [0, 1], [0, 0]])
        fixture.key(left)
        #expect(head(fixture) == [0, 0])
    }

    @Test func wordsAndLineEnds() {
        let fixture = show(["  let total = sum(1)", ""])
        var stops: [Int] = []
        for _ in 0..<7 { fixture.key(right, .option); stops.append(head(fixture)[1]) }
        #expect(stops == [5, 11, 13, 17, 18, 19, 20])
        fixture.key(left, .option)
        fixture.key(left, .option)
        #expect(head(fixture) == [0, 18])
        fixture.key(left, .command)
        #expect(head(fixture) == [0, 2])
        fixture.key(left, .command)
        #expect(head(fixture) == [0, 0])
        fixture.key(right, .command)
        #expect(head(fixture) == [0, 20])
    }

    @Test func upAndDownKeepTheColumn() {
        let fixture = show(["long line one", "ab", "", "long line two"])
        fixture.codeView.setSelection(from: TextPosition(row: 0, utf16Offset: 6), to: TextPosition(row: 0, utf16Offset: 6))
        var stops: [[Int]] = []
        for _ in 0..<3 { fixture.key(down); stops.append(head(fixture)) }
        #expect(stops == [[1, 2], [2, 0], [3, 6]])
        fixture.key(up)
        fixture.key(left)
        // Moved sideways: the old column is forgotten.
        fixture.key(up)
        #expect(head(fixture) == [0, 2])
        fixture.key(up)
        #expect(head(fixture) == [0, 0])
        fixture.key(end)
        fixture.key(down)
        #expect(head(fixture) == [4, 1])
        fixture.key(up, .command)
        #expect(head(fixture) == [0, 0])
    }

    @Test func shiftSelects() {
        let fixture = show(["one two", "three"])
        fixture.key(right)
        fixture.key(right, [.shift, .option])
        #expect(fixture.codeView.selectedString == "ne")
        fixture.key(down, .shift)
        #expect(fixture.codeView.selectedString == "ne two\nthr")
        // Without Shift, to the end it points at.
        fixture.key(left)
        #expect(head(fixture) == [0, 1] && !fixture.codeView.hasSelection)
    }

    @Test func itIsSeenWhereTheKeyboardIs() {
        let fixture = show(["one", "two"]), view = fixture.codeView
        fixture.key(right)
        view.viewWillDraw()
        #expect(view.caret.displayMode == .automatic && view.caret.frame.minY == view.top(ofRow: 0) && abs(view.caret.frame.midX - view.textOrigin - view.charWidth) < 1.5)
        #expect(view.caret.hitTest(view.caret.frame.origin) == nil)
        view.usageHints = [0: "1 usage"]
        view.viewWillDraw()
        #expect(view.caret.frame.minY == CodeView.gapHeight)
        view.forcedEmphasis = false
        view.viewWillDraw()
        #expect(view.caret.displayMode == .hidden)
    }

    @Test func aNewFileHasItAtTheFirstChange() {
        let fixture = CodeFixture(), view = fixture.codeView
        fixture.show(CodeFixture.diff(count: 600, changed: [200]))
        #expect(view.head.map { view.rows[$0.row] } == .removed(old: 200) && !view.hasSelection)
        // Over the fold, which has no text.
        fixture.key(up)
        fixture.key(up, .command)
        guard case .fold = view.rows[0] else { Issue.record("no fold"); return }
        #expect(view.head?.row == 1 && view.firstVisibleRow == 0)
    }

    @Test func itStaysInViewAndWithItsLine() {
        let fixture = CodeFixture(), view = fixture.codeView
        fixture.controller.mode = .full
        let old = CodeFixture.lines(0..<400), new = CodeFixture.lines(0..<400, replacing: [300: "changed 300"])
        fixture.show(CodeFixture.diff(count: 400, changed: [300]))
        view.scrollToRow(0)
        view.moveCaret(toRow: 0)
        for _ in 0..<50 { fixture.key(down) }
        #expect(view.head?.row == 50 && view.isInView(50) && !view.isInView(20))
        fixture.key(pageDown)
        #expect(view.head!.row > 60 && view.isInView(view.head!.row))
        fixture.key(pageUp)
        #expect(view.head?.row == 50 && view.isInView(50))
        fixture.key(right)
        // Two lines more above it, another mode, and a block around it that closes.
        fixture.show(FileDiff(old: TextLines(old), new: TextLines("x\ny\n" + new), hunks: [Hunk(old: 0..<0, new: 0..<2), Hunk(old: 300..<301, new: 302..<303)]))
        #expect(head(fixture) == [52, 1])
        for mode in [DiffMode.split, .unified, .full] {
            fixture.controller.mode = mode
            // Where a fold hides the line, the one above the fold has it.
            #expect(view.head.flatMap { view.rows[$0.row].newLine }.map { $0 <= 52 } == true)
        }
        view.moveCaret(toRow: 52)
        view.show(view.diff!, rows: view.layout.all, mode: .full, hiding: [50..<60])
        #expect(view.head?.row == 49)
    }

    @Test func aLongLineScrollsSideways() {
        let fixture = show([String(repeating: "word ", count: 100), "b"]), view = fixture.codeView
        fixture.key(right, .command)
        #expect(view.head?.utf16Offset == 500 && view.visibleRect.minX > 0 && view.caretArea != nil)
        fixture.key(left, .command)
        #expect(view.visibleRect.minX == 0 && view.caretArea != nil)
        // What a line does not show is one step.
        let cut = show([String(repeating: "a", count: 5000)])
        cut.codeView.setSelection(from: TextPosition(row: 0, utf16Offset: 2000), to: TextPosition(row: 0, utf16Offset: 2000))
        cut.key(right)
        #expect(head(cut) == [0, 5000])
        cut.key(left)
        #expect(head(cut) == [0, 2000])
    }

    @Test func eachHalfOfSplitModeIsWalkedByItself() {
        let fixture = CodeFixture(), view = fixture.codeView
        fixture.controller.mode = .split
        fixture.show(FileDiff(old: TextLines("a\nb\nc\nd\n"), new: TextLines("a\nd\n"), hunks: [Hunk(old: 1..<3, new: 1..<1)]))
        view.selectionSide = .new
        view.moveCaret(toRow: 0)
        fixture.key(down)
        #expect(view.rows[view.head!.row].newLine == 1)
        // A change that only the other half has.
        view.moveCaret(toRow: 1)
        #expect(view.selectionSide == .old && view.head?.row == 1)
    }
}
