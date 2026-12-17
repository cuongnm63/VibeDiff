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
        #expect(marks("xyz4567890", "xyzabcdefg") == ["xyz4567890", "xyzabcdefg"])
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
        #expect(marks("title = \"Ca\u{0300} phe\u{0302} sữa\"", "title = \"Ca\u{0301} phe\u{0302} sữa\"") == ["Ca\u{0300}", "Ca\u{0301}"])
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
        let long = String(repeating: "- ", count: 999)
        #expect(marks(long + " a", long + " b") == ["a", "b"])
        #expect(marks(long + "  a", long + "  b") == nil)
        #expect(marks(long + " a", long + "  b") == nil)
        // 2,000 units in 6,000 bytes are still inside the limit.
        let wide = String(repeating: "。", count: 1999)
        #expect(marks(wide + "a", wide + "b") == ["a", "b"])
    }

    @Test func anInsertionOrDeletionSlidesToTheStartOfAWord() {
        #expect(marks("name.toLowerCase()", "name.trim().toLowerCase()") == ["", "trim()."])
        #expect(marks("name.trim().toLowerCase()", "name.toLowerCase()") == ["trim().", ""])
        #expect(marks("call(total)", "call(tax, total)") == ["", "tax, "])
        #expect(marks("// sổ đặt", "// sổ đen đặt") == ["", "đen "])
        // The empty side moves along.
        #expect(inlineChanges(old: "name.toLowerCase()", new: "name.trim().toLowerCase()").map { [$0.old, $0.new] } == [5..<5, 5..<12])
        // One edge inside a word is enough.
        #expect(marks("return a;", "return await a;") == ["", "await "])
        #expect(marks("return await a;", "return a;") == ["await ", ""])
        #expect(marks("f(a)", "f(all, a)") == ["", "all, "])
        #expect(marks("f(all, a)", "f(a)") == ["all, ", ""])
        // Both edges are already between words, or no slide gets them there.
        #expect(marks("if (a) {", "if (a && b) {") == ["", " && b"])
        #expect(marks("getName()", "getFullName()") == ["", "Full"])
        #expect(marks("large: 1.4,", "large: 1.45,") == ["", "5"])
        #expect(marks("xabab.y", "xababab.y") == ["", "ab"])
    }

    @Test func aReplacementCoversWholeWordsAndNumbers() {
        #expect(marks("let fooBar = 1", "let fooBaz = 1") == ["fooBar", "fooBaz"])
        #expect(marks("color: $red_1;", "color: $red_2;") == ["$red_1", "$red_2"])
        #expect(marks("size: 3.85em", "size: 3.96em") == ["3.85em", "3.96em"])
        #expect(marks("x = oldName.id", "x = newName.id") == ["oldName", "newName"])
        #expect(marks("f(\"coldBrew\")", "f(\"icedLatte\")") == ["coldBrew", "icedLatte"])
        // Only one side has a word at the edge.
        #expect(marks("item(a)", "items[0](a)") == ["", "s[0]"])
        #expect(marks("total-x", "totals+x") == ["total-", "totals+"])
        #expect(marks("trà sữa ngon", "trà sen ngon") == ["sữa", "sen"])
        #expect(marks("end.", "e\u{0302}nd.") == ["end", "e\u{0302}nd"])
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
        /// The rule spelled out on an array: every position to the left that removes the same text, the nearest one first.
        func nearestBetweenWords(_ line: String, _ part: Range<Int>) -> Range<Int> {
            let letters = line.map { $0 }
            var starts = [0]
            for letter in letters { starts.append(starts.last! + letter.utf16.count) }
            let from = starts.firstIndex(of: part.lowerBound)!
            let length = starts.firstIndex(of: part.upperBound)! - from
            func cuts(_ at: Int) -> Bool { at > 0 && at < letters.count && TextWords.isWord(letters[at - 1]) && TextWords.isWord(letters[at]) }
            func without(_ at: Int) -> String { String(letters[..<at] + letters[(at + length)...]) }
            for at in stride(from: from, through: 0, by: -1) {
                guard without(at).utf8.elementsEqual(without(from).utf8) else { break }
                if !cuts(at), !cuts(at + length) { return starts[at]..<starts[at + length] }
            }
            return part
        }
        var slides = 0
        let pieces = ["a", "b", " ", "é", "e\u{0301}", "\u{0301}", "👍", "👍🏽", "🏽", "👩‍👧", "🇻🇳", "🇸", "日", "\t"]
        var generator = SystemRandomNumberGenerator()
        for round in 0..<6000 {
            let common = "same text to pass the limit "
            // Few different pieces repeat often, which is what makes a slide possible.
            let choice = round % 2 == 0 ? pieces : ["a", "b", " ", "é", "👍"]
            func random() -> String { (0..<Int.random(in: 0...6, using: &generator)).map { _ in choice.randomElement(using: &generator)! }.joined() }
            let (head, tail) = (common + random(), random() + common)
            // Every other round only inserts.
            let old = round % 2 == 0 ? common + random() + "|" + random() + common : head + tail
            let new = round % 2 == 0 ? common + random() + "|" + random() + common : head + random() + tail
            guard let raw = differingParts(old[...], new[...]), let result = inlineChanges(old: old[...], new: new[...]) else {
                #expect(old.utf8.elementsEqual(new.utf8))
                continue
            }
            func units(_ text: String, _ range: Range<String.Index>) -> Range<Int> {
                range.lowerBound.utf16Offset(in: text)..<range.upperBound.utf16Offset(in: text)
            }
            let expected = slow(old, new)
            #expect(units(old, raw.old) == expected.0..<expected.1 && units(new, raw.new) == expected.2..<expected.3, "\(old) | \(new)")

            // Moved or widened, what is left outside is still the same text on both sides, cut between characters.
            func outside(_ text: String, _ range: Range<Int>) -> [String] {
                let bounds = [range.lowerBound, range.upperBound].map { String.Index(utf16Offset: $0, in: text) }
                #expect(bounds.allSatisfy { String.Index($0, within: text[...]) != nil }, "\(text)")
                return [String(text[..<bounds[0]]), String(text[bounds[1]...])]
            }
            #expect(zip(outside(old, result.old), outside(new, result.new)).allSatisfy { $0.utf8.elementsEqual($1.utf8) }, "\(old) | \(new)")
            #expect(result.old.count >= raw.old.utf16Count(in: old) && result.new.count >= raw.new.utf16Count(in: new))
            if raw.old.isEmpty != raw.new.isEmpty {
                let (line, part, mark) = raw.old.isEmpty ? (new, units(new, raw.new), result.new) : (old, units(old, raw.old), result.old)
                #expect(mark == nearestBetweenWords(line, part), "\(old) | \(new)")
                slides += mark == part ? 0 : 1
            }
        }
        #expect(slides > 20, "only \(slides) slides were compared")
    }
}

extension Range<String.Index> {
    fileprivate func utf16Count(in text: String) -> Int { text[self].utf16.count }
}
