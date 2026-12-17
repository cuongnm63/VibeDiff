import Testing
@testable import VibeDiffCore

struct CodeSelectionTests {
    private func lines(_ count: Int, replacing replaced: [Int: String] = [:]) -> TextLines {
        TextLines((0..<count).map { (replaced[$0] ?? "line \($0)") + "\n" }.joined())
    }

    private func diff(old: String, new: String, hunks: [Hunk]) -> FileDiff {
        FileDiff(old: TextLines(old), new: TextLines(new), hunks: hunks)
    }

    @Test func copiesOnlyCode() {
        let diff = diff(old: "a\nb\nc\nd\n", new: "a\nB\nc\nd\n", hunks: [Hunk(old: 1..<2, new: 1..<2)])
        let rows: [DiffRow] = [
            .context(old: 0, new: 0), .removed(old: 1), .added(new: 1), .fold(id: 2, count: 5), .context(old: 3, new: 3),
        ]
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: 4, utf16Offset: 1)) == "a\nb\nB\nd")
        #expect(diff.selectedText(rows, from: TextPosition(row: 4, utf16Offset: 1), to: TextPosition(row: 0, utf16Offset: 0)) == "a\nb\nB\nd")
    }

    @Test func partialFirstAndLastRowsAndEmptyRange() {
        let diff = diff(old: "hello\nworld\n", new: "hello\nworld\n", hunks: [])
        let rows: [DiffRow] = [.context(old: 0, new: 0), .context(old: 1, new: 1)]
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: 2), to: TextPosition(row: 1, utf16Offset: 3)) == "llo\nwor")
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: 2), to: TextPosition(row: 0, utf16Offset: 2)) == "")
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: 1, utf16Offset: 99)) == "hello\nworld")
    }

    @Test func selectionThatStartsOrEndsOnAFoldRowSkipsIt() {
        let diff = diff(old: "a\nb\n", new: "a\nb\n", hunks: [])
        let rows: [DiffRow] = [.context(old: 0, new: 0), .fold(id: 1, count: 3), .context(old: 1, new: 1)]
        #expect(diff.selectedText(rows, from: TextPosition(row: 1, utf16Offset: 0), to: TextPosition(row: 2, utf16Offset: 1)) == "b")
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: 1, utf16Offset: 0)) == "a")
    }

    @Test func copiesTabsEmojiAndCombiningMarks() {
        let line = "\tlet te\u{0302}n = \"👍🏽\""
        let diff = diff(old: line + "\n", new: line + "\n", hunks: [])
        let rows: [DiffRow] = [.context(old: 0, new: 0)]
        let length = line.utf16.count
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: 0, utf16Offset: length)) == line)

        let emoji = (line.utf16.count - 1) - "👍🏽".utf16.count
        for inside in 1..<"👍🏽".utf16.count {
            let start = TextPosition(row: 0, utf16Offset: emoji + inside)
            #expect(diff.selectedText(rows, from: start, to: TextPosition(row: 0, utf16Offset: length)) == "👍🏽\"")
            let end = TextPosition(row: 0, utf16Offset: emoji + inside)
            #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: emoji - 1), to: end) == "\"👍🏽")
        }
        let accent = "\tlet t".utf16.count
        #expect(diff.selectedText(rows, from: TextPosition(row: 0, utf16Offset: accent + 1), to: TextPosition(row: 0, utf16Offset: accent + 2)) == "e\u{0302}")
    }

    @Test func relocatesLine() {
        let old = lines(100)
        let inserted = TextLines("a\nb\nc\n" + old.text)
        #expect(old.relocate(line: 50, in: inserted) == 53)
        #expect(old.relocate(line: 0, in: inserted) == 3)
        #expect(old.relocate(line: 50, in: lines(100, replacing: [80: "changed"])) == 50)
        #expect(old.relocate(line: 50, in: old) == 50)
    }

    @Test func relocatesLineInsideReplacedSectionToNearestExistingLine() {
        let old = lines(100)
        let shorter = TextLines((0..<40).map { "line \($0)\n" }.joined() + "x\ny\nz\n" + (60..<100).map { "line \($0)\n" }.joined())
        #expect(old.relocate(line: 41, in: shorter) == 41)
        #expect(old.relocate(line: 50, in: shorter) == 42)
        #expect(old.relocate(line: 70, in: shorter) == 53)
        let deleted = TextLines((0..<40).map { "line \($0)\n" }.joined() + (60..<100).map { "line \($0)\n" }.joined())
        #expect(old.relocate(line: 50, in: deleted) == 40)
        #expect(old.relocate(line: 70, in: deleted) == 50)
        #expect(old.relocate(line: 5, in: TextLines("")) == 0)
        #expect(TextLines("").relocate(line: 0, in: old) == 0)
    }

    @Test func foldAndRemovedRowsMapToTheNearestNewLine() {
        let diff = diff(old: "a\nb\nc\nd\ne\n", new: "a\nB\nc\nd\ne\n", hunks: [Hunk(old: 1..<2, new: 1..<2)])
        #expect(diff.newLine(near: .context(old: 3, new: 3)) == 3)
        #expect(diff.newLine(near: .added(new: 1)) == 1)
        #expect(diff.newLine(near: .removed(old: 1)) == 1)
        #expect(diff.newLine(near: .fold(id: 4, count: 9)) == 4)
        let deletion = self.diff(old: "a\nb\nc\n", new: "a\nc\n", hunks: [Hunk(old: 1..<2, new: 1..<1)])
        #expect(deletion.newLine(near: .removed(old: 1)) == 1)
    }

    @Test func findsTheRowShowingANewLine() {
        let rows: [DiffRow] = [
            .fold(id: 0, count: 6), .context(old: 6, new: 6), .removed(old: 9), .added(new: 9), .context(old: 10, new: 10), .fold(id: 13, count: 7),
        ]
        #expect(rows.firstIndex(coveringNewLine: 3) == 0)
        #expect(rows.firstIndex(coveringNewLine: 6) == 1)
        #expect(rows.firstIndex(coveringNewLine: 9) == 3)
        #expect(rows.firstIndex(coveringNewLine: 15) == 5)
        #expect(rows.firstIndex(coveringNewLine: 99) == 5)
        #expect([DiffRow]().firstIndex(coveringNewLine: 0) == 0)
        #expect([DiffRow.removed(old: 0), .removed(old: 1)].firstIndex(coveringNewLine: 0) == 0)
    }

    @Test func wordsAreLettersDigitsUnderscoreAndDollar() {
        let line: Substring = "let $total_2 = tên + x"
        func word(_ at: Int) -> String {
            let range = TextWords.range(in: line, containing: at)
            let utf16 = line.utf16
            return String(line[utf16.index(utf16.startIndex, offsetBy: range.lowerBound)..<utf16.index(utf16.startIndex, offsetBy: range.upperBound)])
        }
        #expect(word(0) == "let")
        #expect(word(3) == " ")
        #expect(word(6) == "$total_2")
        #expect(word(12) == "$total_2" || word(12) == " ")
        #expect(word(13) == "=")
        #expect(word(15) == "tên")
        #expect(word(line.utf16.count) == "x")
        #expect(TextWords.range(in: "", containing: 0) == 0..<0)
    }

    @Test func estimatesColumnsForTabsWideAndCombiningCharacters() {
        let text = TextLines("abc\n\tx\nab\tx\ntê\u{0302}n\n日本\n👍\n\n")
        #expect(text.estimatedColumns(ofLine: 0, tabWidth: 4) == 3)
        #expect(text.estimatedColumns(ofLine: 1, tabWidth: 4) == 5)
        #expect(text.estimatedColumns(ofLine: 2, tabWidth: 4) == 5)
        #expect(text.estimatedColumns(ofLine: 3, tabWidth: 4) == 3)
        #expect(text.estimatedColumns(ofLine: 4, tabWidth: 4) == 4)
        #expect(text.estimatedColumns(ofLine: 5, tabWidth: 4) == 2)
        #expect(text.estimatedColumns(ofLine: 6, tabWidth: 4) == 0)
    }

    @Test func relocatesARemovedRowByItsOwnLine() {
        let old = TextLines((0..<30).map { "line \($0)\n" }.joined())
        let new = TextLines((0..<30).filter { !(10..<15).contains($0) }.map { "line \($0)\n" }.joined())
        let diff = FileDiff(old: old, new: new, hunks: [Hunk(old: 10..<15, new: 10..<10)])
        let rows = diff.unifiedRows(expanded: [])
        let third = rows.firstIndex(of: .removed(old: 12))!
        #expect(diff.rowIndex(relocating: .removed(old: 12), from: diff, in: rows) == third)
        #expect(diff.rowIndex(relocating: .context(old: 8, new: 8), from: diff, in: rows) == rows.firstIndex(of: .context(old: 8, new: 8))!)
    }
}
