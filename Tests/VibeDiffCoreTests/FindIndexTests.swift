import Foundation
import Testing
@testable import VibeDiffCore

struct FindIndexTests {
    private func diff(_ old: String, _ new: String, _ hunks: [Hunk]) -> FileDiff {
        FileDiff(old: TextLines(old), new: TextLines(new), hunks: hunks)
    }

    private func plain(_ text: String) -> FindIndex { FindIndex(diff(text, text, [])) }

    /// Offsets of the matches on the first line.
    private func offsets(_ text: String, _ typed: String) -> [Range<Int>] {
        plain(text).search(typed, in: .full).matches.filter { $0.line == 0 }.map(\.range)
    }

    private func describe(_ matches: [FindMatch]) -> [String] {
        matches.map { "\($0.column.map { $0 == .old ? "L" : "R" } ?? "")\($0.side == .old ? "-" : "+")\($0.line):\($0.range.lowerBound)" }
    }

    @Test func caseDoesNotCount() {
        #expect(offsets("Foo foo FOO fo", "fOo") == [0..<3, 4..<7, 8..<11])
        #expect(offsets("ĐƯỜNG đường", "Đường") == [0..<5, 6..<11])
    }

    @Test func composedAndDecomposedLettersMatch() {
        let composed = "Tiếng Việt", decomposed = composed.decomposedStringWithCanonicalMapping
        #expect(offsets("x \(composed)", decomposed) == [2..<12])
        #expect(offsets("x \(decomposed)!", composed.uppercased()) == [2..<(2 + decomposed.utf16.count)])
        // A letter never matches a part of an accented one.
        #expect(offsets("\(decomposed) e", "e") == [(decomposed.utf16.count + 1)..<(decomposed.utf16.count + 2)])
        #expect(offsets(composed, "viet").isEmpty)
    }

    @Test func matchesDoNotOverlap() {
        #expect(offsets("aaaa", "aa") == [0..<2, 2..<4])
        #expect(offsets("aaaaa", "aa") == [0..<2, 2..<4])
        #expect(offsets("éaaaa", "aa") == [1..<3, 3..<5])
        #expect(offsets("ababa", "aba") == [0..<3])
    }

    @Test func tabsEmojiAndCarriageReturns() {
        #expect(offsets("\ta\tb", "a\tb") == [1..<4])
        #expect(offsets("👍🏽key👍", "key") == [4..<7])
        #expect(offsets("👍🏽 👍", "👍") == [5..<7])
        #expect(plain("one\r\ntwo\r\n").search("o", in: .full).matches.map(\.line) == [0, 1])
        #expect(plain("one\r\ntwo\r\n").search("e\r", in: .full).matches.count == 1)
        #expect(plain("ab\ncd\n").search("bc", in: .full).matches.isEmpty)
    }

    @Test func nothingToFind() {
        #expect(plain("").search("a", in: .unified).matches.isEmpty)
        #expect(plain("a b\n").search("", in: .unified).matches.isEmpty)
        #expect(plain("a b\n").search("zz", in: .split).matches.isEmpty)
        #expect(offsets("a b", " ") == [1..<2])
        #expect(offsets("a b", "a\nzz") == [0..<1])
    }

    @Test func charactersThatFallApartInLowerCase() {
        // The capital circled M is an emoji, the small one is not, so the joiner no longer joins.
        let joined = "\u{24C2}\u{200D}\u{24C2}"
        #expect(joined.count == 1 && joined.lowercased().count == 2)
        for text in [joined, "\(joined)\(joined) key", "key \(joined)", "a\(joined)"] {
            for typed in ["key", "\u{24D2}", "\u{24DC}", joined, "a", "\u{200D}", "y"] {
                for range in offsets(text, typed) { #expect(range.upperBound <= text.utf16.count) }
            }
        }
        #expect(offsets("\(joined) key", "key") == [4..<7])
        #expect(offsets("x\(joined)y", joined) == [1..<4])
        #expect(offsets(joined, "\u{24DC}").isEmpty)
    }

    @Test func farIntoALongLine() {
        let text = String(repeating: "x", count: 9000) + "needle" + String(repeating: "ế", count: 10) + "needle"
        #expect(offsets(text, "needle") == [9000..<9006, 9016..<9022])
    }

    /// 0 same, 1 replaced by two lines, 2 removed, then 20 more, one of them in the fold.
    private var changed: FileDiff {
        let tail = (0..<20).map { $0 == 12 ? "key tail\n" : "line \($0)\n" }.joined()
        return diff("key same\nkey old\nkey gone\n" + tail, "key same\nkey new\nkey plus\n" + tail + "key end\n",
                    [Hunk(old: 1..<3, new: 1..<3), Hunk(old: 23..<23, new: 23..<24)])
    }

    @Test func orderFollowsTheRowsOfEachMode() {
        let index = FindIndex(changed)
        #expect(describe(index.search("key", in: .unified).matches) == ["+0:0", "-1:0", "-2:0", "+1:0", "+2:0", "+15:0", "+23:0"])
        #expect(describe(index.search("key", in: .full).matches) == ["+0:0", "+1:0", "+2:0", "+15:0", "+23:0"])
        // A context line is on screen twice in split mode, left first.
        #expect(describe(index.search("key", in: .split).matches) == ["L+0:0", "R+0:0", "L-1:0", "R+1:0", "L-2:0", "R+2:0", "L+15:0", "R+15:0", "R+23:0"])
    }

    @Test func aDeletedFileIsSearchedInItsOldVersion() {
        let index = FindIndex(diff("key\nother\n", "", [Hunk(old: 0..<2, new: 0..<0)]))
        for mode in DiffMode.allCases { #expect(index.search("key", in: mode).matches.map(\.side) == [.old]) }
    }

    @Test func agreesWithASlowSearchOnRandomText() {
        var generator = SplitMix(state: 7)
        let alphabet = ["a", "A", "b", "đ", "Đ", "e\u{302}", "ê", "ế", "\t", "👍", "e"]
        func random(_ count: Int) -> String { (0..<count).map { _ in alphabet.randomElement(using: &generator)! }.joined() }
        func fold(_ character: Character) -> String { String(character).lowercased().precomposedStringWithCanonicalMapping }
        for _ in 0..<500 {
            let text = random(30), typed = random(Int.random(in: 1...3, using: &generator))
            let line = Array(text), wanted = typed.map(fold)
            var expected: [Range<Int>] = []
            var at = 0
            while at + wanted.count <= line.count {
                if line[at..<(at + wanted.count)].map(fold) == wanted {
                    let start = String(line[..<at]).utf16.count
                    expected.append(start..<(start + String(line[at..<(at + wanted.count)]).utf16.count))
                    at += wanted.count
                } else { at += 1 }
            }
            #expect(offsets(text, typed) == expected, "\(typed) in \(text)")
        }
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
