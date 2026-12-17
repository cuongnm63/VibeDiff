import Foundation
import Testing
@testable import VibeDiffCore

struct SyntaxTreeTests {
    /// The text of every colored token of one line with its kind.
    private func tokens(_ source: String, _ language: Language, line: Int = 0, lines: Range<Int>? = nil) throws -> [(text: String, kind: TokenKind)] {
        let text = TextLines(source)
        let tree = try #require(SyntaxTree(text, language: language))
        let all = tree.spans(in: lines ?? 0..<text.count)
        let first = lines?.lowerBound ?? 0
        let utf16 = Array(String(text[line]).utf16)
        return all[line - first].map { (String(decoding: utf16[$0.utf16Range], as: UTF16.self), $0.kind) }
    }

    private func kinds(_ tokens: [(text: String, kind: TokenKind)], of text: String) -> Set<TokenKind> {
        Set(tokens.filter { $0.text == text }.map(\.kind))
    }

    @Test func picksLanguage() {
        let expected: [(String, Language?)] = [
            ("a.js", .javascript), ("a.jsx", .javascript), ("a.mjs", .javascript), ("a.cjs", .javascript),
            ("a.ts", .typescript), ("a.mts", .typescript), ("a.cts", .typescript),
            ("src/a.tsx", .tsx), ("a.css", .css), ("a.scss", .scss), ("a.json", .json),
            ("A.TS", .typescript), ("a.md", nil), ("Makefile", nil), (".js", nil),
        ]
        for (path, language) in expected { #expect(Language(path: path) == language, "\(path)") }
    }

    @Test func colorsTypeScript() throws {
        let result = try tokens("const total = sum(1) // x", .typescript)
        #expect(kinds(result, of: "const") == [.keyword])
        #expect(kinds(result, of: "sum") == [.function])
        #expect(kinds(result, of: "1") == [.number])
        #expect(kinds(result, of: "// x") == [.comment])
        #expect(kinds(result, of: "total") == [.variable])
    }

    @Test func colorsTypesAndConstants() throws {
        let result = try tokens("let n: Map<string> = MAX_SIZE + this.size", .typescript)
        #expect(kinds(result, of: "Map") == [.type])
        #expect(kinds(result, of: "string") == [.type])
        #expect(kinds(result, of: "MAX_SIZE") == [.constant])
        #expect(kinds(result, of: "this") == [.keyword])
        #expect(kinds(result, of: "size") == [.property])
    }

    @Test func colorsJSX() throws {
        let result = try tokens(#"const a = <Box id="x" count={2}>hi</Box>; const b = <div className="y" />"#, .tsx)
        #expect(kinds(result, of: "id") == [.attribute])
        #expect(kinds(result, of: "className") == [.attribute])
        #expect(kinds(result, of: "div") == [.tag])
        #expect(kinds(result, of: #""x""#) == [.string])
        #expect(kinds(result, of: "2") == [.number])
        #expect(result.filter { $0.text == "hi" }.isEmpty)
        #expect(kinds(try tokens("<p id=\"a\">x</p>;", .javascript), of: "p") == [.tag])
    }

    @Test func colorsSCSS() throws {
        let variable = try tokens("$main: #fff;", .scss)
        #expect(variable.contains { $0.text == "#fff" && $0.kind == .number })
        #expect(variable.contains { $0.text == "$main" && $0.kind == .variable })
        let include = try tokens("@include box;", .scss)
        #expect(include.contains { $0.text == "@include" && $0.kind == .keyword })
        #expect(include.contains { $0.text == "box" && $0.kind == .function })
        let nested = try tokens(".a {\n  &:hover { margin: 4px 8px; } // x\n}", .scss, line: 1)
        #expect(kinds(nested, of: "margin") == [.property])
        #expect(kinds(nested, of: "4px") == [.number])
        #expect(kinds(nested, of: "// x") == [.comment])
    }

    @Test func colorsCSS() throws {
        let result = try tokens("a.b { color: red; width: 10px }", .css)
        #expect(kinds(result, of: "a") == [.tag])
        #expect(kinds(result, of: "color") == [.property])
        #expect(kinds(result, of: "10px") == [.number])
        #expect(try tokens("a { color: #fff }", .css).contains { $0.text == "#fff" && $0.kind == .number })
    }

    @Test func colorsJSON() throws {
        let result = try tokens(#"{"name": "x", "n": 12, "ok": true}"#, .json)
        #expect(kinds(result, of: #""name""#) == [.property])
        #expect(kinds(result, of: #""x""#) == [.string])
        #expect(kinds(result, of: "12") == [.number])
        #expect(kinds(result, of: "true") == [.keyword])
    }

    @Test func colorsMultilineTemplate() throws {
        let source = "const s = `first\nsecond ${a + 1}\nthird`;\n"
        let middle = try tokens(source, .typescript, line: 1, lines: 1..<2)
        #expect(middle.first?.text == "second ")
        #expect(middle.first?.kind == .string)
        #expect(kinds(middle, of: "a") == [.variable])
        #expect(kinds(middle, of: "1") == [.number])
        let last = try tokens(source, .typescript, line: 2, lines: 2..<3)
        #expect(last.first?.text == "third`")
        #expect(last.first?.kind == .string)
    }

    @Test func multilineCommentColorsEveryLineAndOnlyTheComment() throws {
        let source = "/* a\n   b */ let x = 1\n"
        let first = try tokens(source, .typescript, line: 0)
        #expect(first.map(\.text) == ["/* a"])
        let second = try tokens(source, .typescript, line: 1)
        #expect(second.first?.text == "   b */")
        #expect(second.first?.kind == .comment)
        #expect(kinds(second, of: "let") == [.keyword])
    }

    @Test func offsetsAfterVietnamese() throws {
        let result = try tokens(#""đường" + a"#, .typescript)
        let source = Array(#""đường" + a"#.utf16)
        let plus = try #require(source.firstIndex(of: UInt16(UInt8(ascii: "+"))))
        let tree = try #require(SyntaxTree(TextLines(#""đường" + a"#), language: .typescript))
        let spans = tree.spans(in: 0..<1)[0]
        #expect(spans.contains { $0.utf16Range == plus..<(plus + 1) && $0.kind == .operator })
        #expect(spans.first?.utf16Range == 0..<7)
        #expect(result.first?.text == #""đường""#)
    }

    @Test func offsetsAfterEmojiAndTabs() throws {
        let source = "\tconst s = \"😀\"; const t = 1\n"
        let result = try tokens(source, .typescript)
        #expect(result.contains { $0.text == "\"😀\"" && $0.kind == .string })
        #expect(kinds(result, of: "1") == [.number])
    }

    @Test(arguments: ["function ( { ", "const = = ;;; `abc ${", "<div <<", "{{{{", "/* never closed", "\"unterminated", ""])
    func survivesBrokenCode(_ source: String) throws {
        for language in [Language.javascript, .typescript, .tsx, .css, .scss, .json] {
            let text = TextLines(source)
            let tree = try #require(SyntaxTree(text, language: language))
            #expect(tree.spans(in: 0..<text.count).count == text.count)
        }
    }

    @Test(arguments: [Language.javascript, .typescript, .tsx, .css, .scss, .json])
    func spansAreSortedInsideTheLineAndNeverOverlap(_ language: Language) throws {
        let source = "const a = `x ${f(1)} y`; /* c\n d */ <a b=\"1\">t</a>\n.x { a: b; $c: 1px; @include d; }\n{\"k\": [1, null]}\n"
        let text = TextLines(source)
        let tree = try #require(SyntaxTree(text, language: language))
        let all = tree.spans(in: 0..<text.count)
        for (line, spans) in all.enumerated() {
            var end = 0
            for span in spans {
                #expect(span.utf16Range.lowerBound >= end && !span.utf16Range.isEmpty, "\(language) line \(line)")
                end = span.utf16Range.upperBound
            }
            #expect(end <= text[line].utf16.count, "\(language) line \(line)")
        }
    }

    @Test func askingForLinesBeyondTheEndGivesEmptyLines() throws {
        let text = TextLines("let a = 1\n")
        let tree = try #require(SyntaxTree(text, language: .typescript))
        let result = tree.spans(in: 0..<3)
        #expect(result.count == 3)
        #expect(!result[0].isEmpty && result[1].isEmpty && result[2].isEmpty)
        #expect(tree.spans(in: 5..<5).isEmpty)
    }

    @Test func answersTheSameWhateverTheRequestedRange() throws {
        var source = ""
        for index in 0..<200 { source += "const v\(index) = fn(\(index), \"s\")  // c\n" }
        source += "/* long\n comment\n spanning */\n" + "let tail = `a\nb`\n"
        let text = TextLines(source)
        let tree = try #require(SyntaxTree(text, language: .typescript))
        let whole = tree.spans(in: 0..<text.count)
        for range in [0..<1, 37..<38, 100..<120, 199..<203, 201..<205, text.count - 2..<text.count] {
            #expect(Array(whole[range]) == tree.spans(in: range), "\(range)")
        }
    }

    @Test func linesOverTheLimitAreNotColored() throws {
        let long = "const a = 1; // " + String(repeating: "x", count: 2100)
        let text = TextLines(long + "\nconst b = 2\n")
        let tree = try #require(SyntaxTree(text, language: .typescript))
        let result = tree.spans(in: 0..<2)
        #expect(result[0].isEmpty)
        #expect(!result[1].isEmpty)
    }

    @Test func filesOverTheSizeLimitGetNoTree() {
        let big = TextLines(String(repeating: "let a = 1\n", count: SyntaxTree.byteLimit / 10 + 10))
        #expect(SyntaxTree(big, language: .typescript) == nil)
    }

    @Test func aCancelledParseGivesNoTree() async {
        let text = TextLines(String(repeating: "let a = fn(1, 2, 3)\n", count: 20_000))
        let task = Task.detached { SyntaxTree(text, language: .typescript) }
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test func treesCanBeQueriedFromSeveralThreadsAtOnce() async throws {
        let text = TextLines(String(repeating: "const a = fn(1, \"x\") // c\n", count: 500))
        let tree = try #require(SyntaxTree(text, language: .typescript))
        let expected = tree.spans(in: 0..<text.count)
        await withTaskGroup(of: Bool.self) { group in
            for index in 0..<8 {
                group.addTask { tree.spans(in: (index * 50)..<(index * 50 + 50)) == Array(expected[(index * 50)..<(index * 50 + 50)]) }
            }
            for await same in group { #expect(same) }
        }
    }

    @Test func crlfLinesKeepTheirOffsetsAndTemplateStrings() throws {
        let source = "const a = 1 // x\r\nlet b = `t\r\nu`\r\nlet c = \"é\" + d\r\n"
        let text = TextLines(source)
        let tree = try #require(SyntaxTree(text, language: .typescript))
        let spans = tree.spans(in: 0..<text.count)
        #expect(spans.count == 4)
        let first = Array(String(text[0]).utf16)
        #expect(spans[0].contains { String(decoding: first[$0.utf16Range], as: UTF16.self) == "// x" && $0.kind == .comment })
        #expect(spans[1].last?.kind == .string && spans[1].last?.utf16Range.upperBound == text[1].utf16.count)
        #expect(spans[2].first?.kind == .string && spans[2].first?.utf16Range == 0..<2)
        let last = Array(String(text[3]).utf16)
        #expect(spans[3].contains { String(decoding: last[$0.utf16Range], as: UTF16.self) == "+" && $0.kind == .operator })
    }

    @Test func aLongLineBetweenTwoOrdinaryOnesDoesNotChangeTheirColors() throws {
        let long = "const x = [" + String(repeating: "1,", count: 1500) + "]"
        let text = TextLines("const a = 1\n" + long + "\nconst b = 2 // c\n")
        let tree = try #require(SyntaxTree(text, language: .typescript))
        let spans = tree.spans(in: 0..<3)
        #expect(spans[1].isEmpty)
        #expect(spans[0].first?.kind == .keyword && spans[2].last?.kind == .comment)
    }
}
