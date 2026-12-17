import Testing
@testable import VibeDiffCore

struct InlineDiffTests {
    private func marked(_ line: String, _ range: Range<Int>) -> String {
        let units = line.utf16
        return String(line[units.index(units.startIndex, offsetBy: range.lowerBound)..<units.index(units.startIndex, offsetBy: range.upperBound)])
    }

    private func marks(_ old: String, _ new: String) -> [String]? {
        inlineChanges(old: old[...], new: new[...]).map { [marked(old, $0.old), marked(new, $0.new)] }
    }

    @Test func marksChangedWords() throws {
        let result = try #require(inlineChanges(old: "if (a) {", new: "if (a && b) {"))
        #expect(result.old == 5..<5)
        #expect(result.new == 5..<10)
        #expect(marks("if (a) {", "if (a && b) {") == ["", " && b"])
        #expect(marks("let total = 1", "let total = 25") == ["1", "25"])
        #expect(marks("remove this word", "remove word") == ["this ", ""])
    }

    @Test func prefixAndSuffixNeverOverlap() {
        #expect(marks("aaa", "aaaaa") == ["", "aa"])
        #expect(marks("abab", "ab") == ["ab", ""])
        #expect(marks("x = [1, 1]", "x = [1, 1, 1]") == ["", ", 1"])
    }

    @Test func linesWithLittleInCommonGetNoMarks() {
        #expect(marks("alpha", "12345") == nil)
        #expect(marks("        alpha", "        12345") == nil)
        #expect(marks("\t\tfoo bar", "\t\t12 34") == nil)
        #expect(marks("", "added") == nil)
        #expect(marks("    ", "    added") == nil)
        // 1 of 10 characters in common, then 3 of 10.
        #expect(marks("x234567890", "xabcdefghi") == nil)
        #expect(marks("xyz4567890", "xyzabcdefg") == ["4567890", "abcdefg"])
    }

    @Test func equalLinesHaveNothingToMark() {
        #expect(marks("same", "same") == nil)
        #expect(marks("", "") == nil)
    }

    @Test func rangesNeverSplitACharacter() {
        // Both start with the same scalar, or share their last one.
        #expect(marks("ok = \"👍🏽\" + name", "ok = \"👍🏿\" + name") == ["👍🏽", "👍🏿"])
        #expect(marks("ok = \"👩‍👩‍👧\" + name", "ok = \"👨‍👩‍👧\" + name") == ["👩‍👩‍👧", "👨‍👩‍👧"])
        #expect(marks("flag = 🇻🇳🇻🇳;", "flag = 🇻🇳🇸🇳;") == ["🇻🇳", "🇸🇳"])
        #expect(marks("flag = 🇻🇳;", "flag = 🇻🇳🇸🇪;") == ["", "🇸🇪"])
    }

    @Test func vietnameseWithCombiningMarksIsMarkedByWholeLetters() {
        #expect(marks("title = \"Ca\u{0300} phe\u{0302} sữa\"", "title = \"Ca\u{0301} phe\u{0302} sữa\"") == ["a\u{0300}", "a\u{0301}"])
        #expect(marks("title = \"Cà phê\"", "title = \"Cà phê sữa 👍🏽\"") == ["", " sữa 👍🏽"])
        #expect(marks("x = \"e\"", "x = \"e\u{0302}\"") == ["e", "e\u{0302}"])
    }

    @Test func tabsAndOffsetsCountInUTF16() throws {
        let result = try #require(inlineChanges(old: "\t\"🙂\" + a;", new: "\t\"🙂\" + bc;"))
        #expect(result.old == 8..<9)
        #expect(result.new == 8..<10)
    }

    @Test func worksOnSlicesOfALargerText() throws {
        let old = TextLines("first\r\nlet a = 1\r\n")
        let new = TextLines("first\r\nlet a = 12\r\n")
        let result = try #require(inlineChanges(old: old[1], new: new[1]))
        #expect(result.old == 9..<9)
        #expect(result.new == 9..<10)
    }

    @Test func linesOverTheLengthLimitGetNoMarks() {
        let long = String(repeating: "a", count: 2000)
        #expect(marks(long, long.dropLast() + "b") == ["a", "b"])
        #expect(marks(long + "a", long + "b") == nil)
        #expect(marks(long, long + "b") == nil)
        // 2,000 units in 6,000 bytes are still inside the limit.
        let wide = String(repeating: "日", count: 1999)
        #expect(marks(wide + "a", wide + "b") == ["a", "b"])
    }

    @Test func agreesWithAComparisonOfCharacters() {
        func slow(_ old: String, _ new: String) -> (Int, Int, Int, Int) {
            let a = old.map(String.init), b = new.map(String.init)
            func same(_ x: String, _ y: String) -> Bool { x.utf8.elementsEqual(y.utf8) }
            var head = 0
            while head < min(a.count, b.count), same(a[head], b[head]) { head += 1 }
            var tail = 0
            while tail < min(a.count, b.count) - head, same(a[a.count - 1 - tail], b[b.count - 1 - tail]) { tail += 1 }
            func units(_ parts: ArraySlice<String>) -> Int { parts.reduce(0) { $0 + $1.utf16.count } }
            return (units(a[..<head]), units(a[..<(a.count - tail)]), units(b[..<head]), units(b[..<(b.count - tail)]))
        }
        let pieces = ["a", "b", " ", "é", "e\u{0301}", "\u{0301}", "👍", "👍🏽", "🏽", "👩‍👧", "🇻🇳", "🇸", "日", "\t"]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            let common = "same text to pass the limit "
            func random() -> String { (0..<Int.random(in: 0...6, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined() }
            let old = common + random() + "|" + random() + common
            let new = common + random() + "|" + random() + common
            guard let result = inlineChanges(old: old[...], new: new[...]) else {
                #expect(old.utf8.elementsEqual(new.utf8))
                continue
            }
            let expected = slow(old, new)
            #expect((result.old.lowerBound, result.old.upperBound, result.new.lowerBound, result.new.upperBound) == expected, "\(old) | \(new)")
        }
    }
}
