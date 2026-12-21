import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

nonisolated private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func hit() { lock.withLock { count += 1 } }
}

@Suite(.serialized) @MainActor
struct DiffModeTests {
    private let line = Theme.lineHeight

    private func text(_ lines: [String]) -> TextLines { TextLines(lines.map { $0 + "\n" }.joined()) }

    /// Line 1 replaced by one line, lines 2 and 3 removed, 5 removed, 7 replaced by three.
    private var uneven: FileDiff {
        FileDiff(old: text(["zero", "one old", "two", "three", "four", "five", "six", "seven old", "eight"]),
                 new: text(["zero", "one new", "four", "six", "seven new", "plus a", "plus b", "eight"]),
                 hunks: [Hunk(old: 1..<4, new: 1..<2), Hunk(old: 5..<6, new: 3..<3), Hunk(old: 7..<8, new: 4..<7)])
    }

    private func open(_ diff: FileDiff, _ mode: DiffMode, width: CGFloat = 800, height: CGFloat = 400, path: String = "a.swift") -> CodeFixture {
        let fixture = CodeFixture(width: width, height: height)
        fixture.controller.mode = mode
        fixture.show(diff, path: path)
        return fixture
    }

    /// Distance from the top of the window to the row that shows a new line; nil when no row does.
    private func height(ofNewLine number: Int, _ view: CodeView) -> Double? {
        view.rows.firstIndex { $0.newLine == number }.map { (Double($0) - view.topRow) * Double(Theme.lineHeight) }
    }

    private func same(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return false }
        return abs(a - b) < 0.01
    }

    /// A window point over the text of one half of split mode.
    private func point(_ fixture: CodeFixture, _ side: LineSide, row: Int, column: Int) -> NSPoint {
        let view = fixture.codeView
        let half = view.columns.first { $0.side == side }!
        return view.convert(NSPoint(x: half.textOrigin + CGFloat(column) * view.charWidth + 1, y: CGFloat(row) * line + 4), to: nil)
    }

    private func drag(_ fixture: CodeFixture, from start: NSPoint, to end: NSPoint) {
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, start))
        fixture.codeView.mouseDragged(with: fixture.mouse(.leftMouseDragged, end))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, end))
    }

    // MARK: Switching

    @Test func eachModeShowsItsRows() {
        let fixture = open(uneven, .unified)
        #expect(fixture.codeView.rows == uneven.unifiedRows(expanded: []))
        fixture.controller.mode = .split
        #expect(fixture.codeView.rows == uneven.rows(in: .split, expanded: []))
        #expect(fixture.codeView.columns.map(\.side) == [.old, .new])
        fixture.controller.mode = .full
        #expect(fixture.codeView.rows == uneven.fullRows())
        #expect(fixture.codeView.deletions == [3])
        fixture.controller.mode = .unified
        #expect(fixture.codeView.deletions.isEmpty)
        #expect(fixture.controller.headerCounts.string == "+4  \u{2212}5")
    }

    @Test func switchingKeepsTheLineBeingReadAtTheSameHeight() {
        let fixture = open(CodeFixture.diff(count: 600, changed: CodeFixture.spread(600)), .unified)
        let view = fixture.codeView
        view.scrollToRow(view.rows.firstIndex { $0.newLine == 302 }!, offset: 5)
        #expect(same(height(ofNewLine: 302, view), -5))
        for mode in [DiffMode.split, .full, .unified, .full, .split, .unified] {
            fixture.controller.mode = mode
            #expect(same(height(ofNewLine: 302, view), -5), "\(mode)")
        }
    }

    @Test func aLineThatTheNewModeDoesNotHaveGivesWayToTheNextOne() {
        let fixture = open(CodeFixture.diff(count: 600, changed: CodeFixture.spread(600)), .unified)
        let view = fixture.codeView
        let removed = view.rows.firstIndex(of: .removed(old: 300))!
        view.scrollToRow(removed)
        fixture.controller.mode = .full
        #expect(same(height(ofNewLine: 300, view), Double(line)))
    }

    @Test func aLineHiddenByAFoldMovesToTheFold() {
        let fixture = open(CodeFixture.diff(count: 4000, changed: [10] + CodeFixture.spread(4000, from: 3000)), .full)
        let view = fixture.codeView
        view.scrollToRow(1500)
        fixture.controller.mode = .unified
        guard case .fold(let id, let count) = view.rows[view.firstVisibleRow] else { Issue.record("no fold at the top"); return }
        #expect((id..<(id + count)).contains(1500))
    }

    @Test func theCurrentChangeStaysInPlaceWhenAFoldAboveItOpens() {
        let fixture = open(CodeFixture.diff(count: 6000, changed: [5] + CodeFixture.spread(6000, from: 5000)), .unified)
        let view = fixture.codeView
        _ = fixture.controller.step(.next)
        _ = fixture.controller.step(.next)
        let start = view.markedChange!.lowerBound
        #expect(view.rows[start] == .removed(old: 5000))
        let before = Double(start) - view.topRow
        #expect(before > 0)
        for mode in [DiffMode.full, .split, .full, .unified] {
            fixture.controller.mode = mode
            let marked = view.markedChange!
            #expect(view.rows[marked].contains { $0.newLine == 5000 || $0.oldLine == 5000 }, "\(mode)")
            #expect(marked.count == (mode == .unified ? 2 : 1))
            // At the top of the file there may be nothing to scroll.
            let expected = min(before, Double(marked.lowerBound))
            #expect(abs(Double(marked.lowerBound) - view.topRow - expected) < 0.01, "\(mode)")
        }
    }

    @Test func switchingStartsNoParseAndKeepsTheColors() async {
        let parses = Count()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: { lines, language in
            parses.hit()
            return SyntaxTree(lines, language: language)
        }))
        let diff = FileDiff(old: text(["let a = 1", "let b = 2"]), new: text(["let a = 1", "const b = 2"]), hunks: [Hunk(old: 1..<2, new: 1..<2)])
        fixture.show(diff, path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        #expect(parses.value == 2)
        for mode in [DiffMode.split, .full, .unified] {
            fixture.controller.mode = mode
            fixture.draw()
            for (row, side) in fixture.codeView.rows.indices.flatMap({ row in fixture.codeView.columns.map { (row, $0.side) } }) {
                guard let shown = fixture.codeView.displayLine(row, in: side) else { continue }
                #expect(CFArrayGetCount(CTLineGetGlyphRuns(shown.line)) > 1, "\(mode) row \(row)")
            }
        }
        await pump(0.2)
        #expect(parses.value == 2)
    }

    @Test func foldsOpenedInOneModeStayOpenInTheOther() {
        let fixture = open(CodeFixture.diff(count: 100, changed: [30, 70]), .unified)
        let view = fixture.codeView
        let folds = { view.rows.compactMap { row -> Int? in if case .fold(let id, _) = row { id } else { nil } } }
        #expect(folds() == [0, 34, 74])
        view.onToggleFold?(34)
        fixture.controller.mode = .split
        #expect(folds() == [0, 74])
        view.scrollToRow(0)
        fixture.click(point(fixture, .new, row: 0, column: 3))
        #expect(folds() == [74])
        fixture.controller.mode = .full
        #expect(folds().isEmpty)
        fixture.controller.mode = .unified
        #expect(folds() == [74])
    }

    @Test func aRefreshRightAfterASwitchArrivesInTheNewMode() async {
        let fixture = CodeFixture(syntax: SyntaxColors(parse: { lines, language in
            Thread.sleep(forTimeInterval: 0.03)
            return SyntaxTree(lines, language: language)
        }))
        let changed = CodeFixture.spread(400)
        let first = CodeFixture.diff(count: 400, changed: changed)
        fixture.show(first, path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        let view = fixture.codeView
        view.scrollToRow(view.rows.firstIndex { $0.newLine == 202 }!, offset: 3)

        let edited = "inserted\n" + first.new.text
        let hunks = [Hunk(old: 0..<0, new: 0..<1)] + changed.map { Hunk(old: $0..<($0 + 1), new: ($0 + 1)..<($0 + 2)) }
        let second = FileDiff(old: first.old, new: TextLines(edited), hunks: hunks)
        // Once with the refresh already on its way, once before it.
        fixture.show(second, path: "a.ts")
        #expect(view.diff == first)
        fixture.controller.mode = .split
        #expect(view.rows == first.rows(in: .split, expanded: []))
        #expect(await waitUntil { view.diff == second })
        #expect(view.mode == .split && view.rows == second.rows(in: .split, expanded: []))
        #expect(same(height(ofNewLine: 203, view), -3))

        fixture.controller.mode = .full
        fixture.show(first, path: "a.ts")
        #expect(await waitUntil { view.diff == first })
        #expect(view.mode == .full && view.rows == first.fullRows())
        #expect(same(height(ofNewLine: 202, view), -3))
    }

    @Test(arguments: [DiffMode.split, .full])
    func refreshKeepsTheReadingPositionAndTheBar(_ mode: DiffMode) {
        let changed = CodeFixture.spread(400)
        let first = CodeFixture.diff(count: 400, changed: changed)
        let fixture = open(first, mode)
        let view = fixture.codeView
        view.scrollToRow(view.rows.firstIndex { $0.newLine == 198 }!)
        _ = fixture.controller.step(.next)
        view.scrollToRow(view.rows.firstIndex { $0.newLine == 198 }!, offset: 5)
        #expect(view.rows[view.markedChange!].first?.newLine == 200)

        let hunks = [Hunk(old: 0..<0, new: 0..<2)] + changed.map { Hunk(old: $0..<($0 + 1), new: ($0 + 2)..<($0 + 3)) }
        fixture.show(FileDiff(old: first.old, new: TextLines("new a\nnew b\n" + first.new.text), hunks: hunks))
        #expect(same(height(ofNewLine: 200, view), -5))
        #expect(view.rows[view.markedChange!].first?.newLine == 202)
    }

    // MARK: Kinds of files

    @Test(arguments: DiffMode.allCases)
    func deletedNewRenamedAndEmptyFiles(_ mode: DiffMode) {
        let one = text(["a", "b"])
        let deleted = open(FileDiff(old: one, new: TextLines(""), hunks: [Hunk(old: 0..<2, new: 0..<0)]), mode)
        #expect(deleted.codeView.visibleText == "a\nb")
        deleted.codeView.selectAll(nil)
        #expect(deleted.codeView.selectedString == "a\nb")
        #expect(deleted.controller.step(.next) && deleted.codeView.markedChange == 0..<2)
        deleted.draw()

        let added = open(FileDiff(old: TextLines(""), new: one, hunks: [Hunk(old: 0..<0, new: 0..<2)]), mode)
        #expect(added.codeView.visibleText == "a\nb")
        added.codeView.selectAll(nil)
        #expect(added.codeView.selectedString == "a\nb")
        added.draw()

        let renamed = CodeFixture()
        renamed.controller.mode = mode
        renamed.show(FileDiff(old: one, new: text(["a", "c"]), hunks: [Hunk(old: 1..<2, new: 1..<2)]), path: "new.swift", oldPath: "old.swift")
        #expect(renamed.controller.headerPath == "old.swift \u{2192} new.swift")
        #expect(renamed.codeView.visibleText == (mode == .full ? "a\nc" : "a\nb\nc"))

        let empty = open(FileDiff(old: TextLines(""), new: TextLines(""), hunks: []), mode)
        #expect(empty.controller.message == "Empty file")
        empty.controller.mode = .split
        #expect(empty.codeView.rows.isEmpty)
    }

    @Test func noFinalNewlineCarriageReturnsAndChangesAtBothEnds() {
        let diff = FileDiff(old: TextLines("first\r\nsame\r\nlast"), new: TextLines("FIRST\r\nsame\r\nlast!"),
                            hunks: [Hunk(old: 0..<1, new: 0..<1), Hunk(old: 2..<3, new: 2..<3)])
        let fixture = open(diff, .split)
        fixture.click(point(fixture, .old, row: 0, column: 0))
        fixture.codeView.selectAll(nil)
        #expect(fixture.codeView.selectedString == "first\nsame\nlast")
        #expect(fixture.controller.step(.next) && fixture.codeView.markedChange == 0..<1)
        #expect(fixture.controller.step(.next) && fixture.codeView.markedChange == 2..<3)
        #expect(!fixture.controller.step(.next))
        #expect(fixture.codeView.inlineMark(.new, 2) == 4..<5)
        #expect(fixture.codeView.inlineMark(.old, 2) == 4..<4)
    }

    // MARK: Deletions in full file mode

    @Test func fullFileStopsWhereLinesWereDeleted() {
        let old = (0..<200).map { "line \($0)" }
        var new = old
        new[100] = "changed"
        new.removeLast(2)
        new.remove(at: 50)
        new.removeFirst(3)
        let diff = FileDiff(old: text(old), new: text(new), hunks: [
            Hunk(old: 0..<3, new: 0..<0), Hunk(old: 50..<51, new: 47..<47), Hunk(old: 100..<101, new: 96..<97), Hunk(old: 198..<200, new: 194..<194),
        ])
        let fixture = open(diff, .full)
        let view = fixture.codeView
        var stops: [Range<Int>] = []
        // Bounded, so a step that does not move on fails instead of hanging.
        while stops.count < 10, fixture.controller.step(.next) {
            stops.append(view.markedChange!)
            let height = Double(view.markedChange!.lowerBound) - view.topRow
            #expect(height >= 0 && height <= view.visibleRowCount + 0.01, "\(stops.last!) is out of view")
        }
        #expect(stops == [0..<0, 47..<47, 96..<97, 194..<194])

        // The bar is on the last deletion and stays there in the other modes and after a refresh.
        fixture.controller.mode = .unified
        #expect(view.rows[view.markedChange!] == [.removed(old: 198), .removed(old: 199)])
        fixture.controller.mode = .split
        #expect(view.rows[view.markedChange!] == [.removed(old: 198), .removed(old: 199)])
        fixture.controller.mode = .full
        #expect(view.markedChange == 194..<194)
        fixture.show(FileDiff(old: diff.old, new: text(["top"] + new), hunks: [Hunk(old: 0..<3, new: 0..<1)] + diff.hunks.dropFirst().map {
            Hunk(old: $0.old, new: ($0.new.lowerBound + 1)..<($0.new.upperBound + 1))
        }))
        #expect(view.markedChange == 195..<195)

        var back: [Range<Int>] = []
        while back.count < 10, fixture.controller.step(.previous) { back.append(view.markedChange!) }
        #expect(back == [97..<98, 48..<48, 0..<1])
    }

    // MARK: Selection

    @Test func aDragStaysOnTheSideWhereItBegan() {
        let fixture = open(uneven, .split)
        let view = fixture.codeView
        // 0 zero | 1 one old, one new | 2 two, – | 3 three, – | 4 four | 5 five, – | 6 six | 7 seven | 8 –, plus a | 9 –, plus b | 10 eight
        #expect(view.rows.count == 11)
        drag(fixture, from: point(fixture, .old, row: 1, column: 4), to: point(fixture, .new, row: 4, column: 2))
        #expect(view.selectedString == "old\ntwo\nthree\nfour")
        drag(fixture, from: point(fixture, .new, row: 1, column: 4), to: point(fixture, .old, row: 4, column: 2))
        #expect(view.selectedString == "new\n")
        drag(fixture, from: point(fixture, .new, row: 1, column: 4), to: point(fixture, .new, row: 4, column: 2))
        #expect(view.selectedString == "new\nfo")
        // From a filler row to a filler row.
        drag(fixture, from: point(fixture, .new, row: 2, column: 1), to: point(fixture, .new, row: 5, column: 3))
        #expect(view.selectedString == "four")
        drag(fixture, from: point(fixture, .old, row: 7, column: 6), to: point(fixture, .old, row: 9, column: 0))
        #expect(view.selectedString == "old")
    }

    @Test func selectAllTakesTheSideOfTheLastClick() {
        let fixture = open(uneven, .split)
        let view = fixture.codeView
        view.selectAll(nil)
        #expect(view.selectedString == uneven.new.text.dropLast())
        fixture.click(point(fixture, .old, row: 2, column: 1))
        view.selectAll(nil)
        #expect(view.selectedString == uneven.old.text.dropLast())
        // Extending with Shift does not move the selection to the other side.
        fixture.click(point(fixture, .old, row: 0, column: 0))
        fixture.click(point(fixture, .new, row: 0, column: 2), shift: true)
        #expect(view.selectedString == "zero")
        fixture.click(point(fixture, .new, row: 1, column: 5), clicks: 2)
        #expect(view.selectedString == "new")
        NSPasteboard.general.clearContents()
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "new")
    }

    @Test func selectAllFollowsAFileThatIsDeletedAndRestoredWhileOpen() {
        let before = text(["a", "b", "c"])
        let changed = FileDiff(old: before, new: text(["a", "B", "c"]), hunks: [Hunk(old: 1..<2, new: 1..<2)])
        let deleted = FileDiff(old: before, new: TextLines(""), hunks: [Hunk(old: 0..<3, new: 0..<0)])
        let fixture = open(changed, .split)
        let view = fixture.codeView
        func selectAll() -> String {
            view.selectAll(nil)
            return view.selectedString
        }
        #expect(selectAll() == "a\nB\nc")
        fixture.show(deleted)
        #expect(selectAll() == "a\nb\nc")
        fixture.show(changed)
        #expect(selectAll() == "a\nB\nc")
        let restored = open(deleted, .split)
        restored.show(changed)
        restored.codeView.selectAll(nil)
        #expect(restored.codeView.selectedString == "a\nB\nc")
        // Any other refresh leaves the side of the last click alone.
        fixture.click(point(fixture, .old, row: 0, column: 0))
        fixture.show(FileDiff(old: before, new: text(["a", "X", "c"]), hunks: [Hunk(old: 1..<2, new: 1..<2)]))
        #expect(selectAll() == "a\nb\nc")
    }

    @Test func fullFileCopiesTheFile() {
        let fixture = open(uneven, .full)
        fixture.codeView.selectAll(nil)
        #expect(fixture.codeView.selectedString == uneven.new.text.dropLast())
    }

    @Test func aSelectionEndsWithTheModeItWasMadeIn() {
        let fixture = open(uneven, .split)
        fixture.codeView.selectAll(nil)
        fixture.controller.mode = .unified
        #expect(!fixture.codeView.hasSelection)
    }

    @Test func visibleTextHasBothSidesOnce() {
        let fixture = open(uneven, .split)
        #expect(fixture.codeView.visibleText == "zero\none old\none new\ntwo\nthree\nfour\nfive\nsix\nseven old\nseven new\nplus a\nplus b\neight")
    }

    // MARK: Width

    @Test func bothSidesScrollSidewaysTogetherToTheEndOfTheLongestLine() {
        let long = String(repeating: "abcdefghij", count: 30)
        let diff = FileDiff(old: text(["short", long]), new: text(["short", long + "Z"]), hunks: [Hunk(old: 1..<2, new: 1..<2)])
        let fixture = open(diff, .split)
        let view = fixture.codeView
        let before = view.columns
        fixture.codeView.scrollBy(dx: 100_000)
        let after = view.columns
        let moved = view.visibleRect.minX
        #expect(moved > 0)
        for (a, b) in zip(before, after) {
            #expect(a.textOrigin == b.textOrigin && b.minX - a.minX == moved)
            let end = b.textOrigin + CGFloat(long.count) * view.charWidth
            #expect(end < b.maxX && end > b.textMinX)
        }
        // A click at the end of the line on each side finds the end.
        for side in [LineSide.old, .new] {
            let half = after.first { $0.side == side }!
            fixture.click(view.convert(NSPoint(x: half.maxX - 2, y: line + 4), to: nil))
            #expect(view.head == TextPosition(row: 1, utf16Offset: side == .old ? long.count : long.count + 1))
        }
    }

    @Test func aDragThatDriftsOverTheSeparatorScrollsSidewaysOnlyPastTheOtherGutter() {
        let long = String(repeating: "abcdefghij", count: 30)
        let diff = FileDiff(old: text([long, "a", long]), new: text([long, "b", long]), hunks: [Hunk(old: 1..<2, new: 1..<2)])
        let fixture = open(diff, .split)
        let view = fixture.codeView
        /// Drags from a line of one half to a distance from the separator, and gives the sideways scroll of some ticks.
        func scroll(_ side: LineSide, to distance: CGFloat) -> CGFloat {
            view.scrollTo(x: 500, y: 0)
            let half = view.columns.first { $0.side == side }!
            let separator = view.columns[1].minX
            let start = view.convert(NSPoint(x: half.textMinX + 40, y: 4), to: nil)
            let end = view.convert(NSPoint(x: separator + distance, y: 2 * line + 4), to: nil)
            view.mouseDown(with: fixture.mouse(.leftMouseDown, start))
            view.mouseDragged(with: fixture.mouse(.leftMouseDragged, end))
            for _ in 0..<5 { view.autoscrollTick() }
            defer { view.mouseUp(with: fixture.mouse(.leftMouseUp, end)) }
            return view.visibleRect.minX - 500
        }
        let gutter = view.gutterWidth
        #expect(scroll(.old, to: 2) == 0)
        #expect(scroll(.old, to: gutter - 2) == 0)
        #expect(scroll(.old, to: gutter + 10) > 0)
        #expect(scroll(.new, to: gutter - 2) == 0)
        #expect(scroll(.new, to: 2) == 0)
        #expect(scroll(.new, to: -10) < 0)

        // Past the zone the hidden end of the line can be reached.
        view.scrollTo(x: 0, y: 0)
        let start = point(fixture, .old, row: 0, column: 0)
        let end = view.convert(NSPoint(x: view.columns[1].minX + gutter + 60, y: 4), to: nil)
        view.mouseDown(with: fixture.mouse(.leftMouseDown, start))
        view.mouseDragged(with: fixture.mouse(.leftMouseDragged, end))
        for _ in 0..<400 { view.autoscrollTick() }
        #expect(view.selectedString == long)
        view.mouseUp(with: fixture.mouse(.leftMouseUp, end))
    }

    @Test func linesOverTheLimitAreCutInSplitModeAndCopiedInFull() {
        let long = String(repeating: "x", count: 5000)
        let fixture = open(FileDiff(old: text([long]), new: text([long + "y"]), hunks: [Hunk(old: 0..<1, new: 0..<1)]), .split)
        #expect(fixture.codeView.displayLine(0, in: .old)?.map.shownLength == CodeView.maxLineLength)
        #expect(fixture.codeView.inlineMark(.new, 0) == nil)
        fixture.codeView.selectAll(nil)
        #expect(fixture.codeView.selectedString == long + "y")
    }

    // MARK: Marks within a line

    @Test func marksAreFoundOnlyForTheRowsBeingDrawn() {
        let diff = CodeFixture.diff(count: 10_000, changed: CodeFixture.spread(10_000))
        for mode in DiffMode.allCases {
            let fixture = open(diff, mode)
            fixture.draw()
            // The whole file has marks beside its lines instead of within them.
            #expect(mode == .full ? fixture.codeView.markCache.isEmpty : (1..<60).contains(fixture.codeView.markCache.count), "\(mode)")
        }
    }

    @Test(arguments: DiffMode.allCases)
    func scrollingNeverDropsTheLinesOnScreen(_ mode: DiffMode) {
        let fixture = open(CodeFixture.diff(count: 4000, changed: CodeFixture.spread(4000)), mode)
        let view = fixture.codeView
        var queries = 0
        var lines = 0
        view.colorSource = { _, range in
            queries += 1
            lines += range.count
            return range.map { _ in [] }
        }
        view.scrollToRow(0)
        fixture.draw()
        // Far more lines than the cache holds. A step brings three new rows, so a few queries for a few lines.
        for row in stride(from: 3, to: 3000, by: 3) {
            queries = 0
            lines = 0
            view.scrollToRow(row)
            fixture.draw()
            #expect(queries <= 4 && lines <= 16, "row \(row): \(queries) queries for \(lines) lines")
        }
    }

    @Test func marksCoverWholeCharactersAfterTabs() {
        let old = "\tlabel = \"Ca\u{0300} phe\u{0302} 👍🏽\""
        let new = "\tlabel = \"Ca\u{0300} phe\u{0302} 👍🏿\""
        let fixture = open(FileDiff(old: text([old]), new: text([new]), hunks: [Hunk(old: 0..<1, new: 0..<1)]), .unified)
        let start = new.utf16.count - 5
        #expect(fixture.codeView.inlineMark(.old, 0) == start..<(start + 4))
        #expect(fixture.codeView.inlineMark(.new, 0) == start..<(start + 4))
        let shown = fixture.codeView.displayLine(0)!
        #expect(shown.displayOffset(start) == start + 3)
    }

    @Test func linesWithoutAPairHaveNoMark() {
        let fixture = open(uneven, .full)
        #expect(fixture.codeView.inlineMark(.new, 4) == 6..<9)
        #expect(fixture.codeView.inlineMark(.new, 5) == nil)
        #expect(fixture.codeView.inlineMark(.old, 2) == nil)
    }
}
