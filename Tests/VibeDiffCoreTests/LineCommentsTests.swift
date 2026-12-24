import Testing
@testable import VibeDiffCore

struct LineCommentsTests {
    /// The text after toggling, with what is selected then.
    private func toggled(_ text: String, _ lines: ClosedRange<Int>, _ path: String, selecting: Range<Int>? = nil) -> (text: String, selected: Range<Int>)? {
        let text = TextLines(text), tree = Language(path: path).flatMap { SyntaxTree(text, language: $0) }
        let first = lines.first { !text[$0].allSatisfy(\.isWhitespace) } ?? lines.lowerBound
        guard let marks = CommentMarks(path: path, line: first, in: text, tree: tree),
              let (edit, selection) = text.togglingComments(lines, marks, selection: selecting ?? 0..<0) else { return nil }
        return (text.applying(edit).text, selection)
    }

    /// There and back again.
    private func check(_ text: String, _ lines: ClosedRange<Int>, _ path: String, _ expected: String) {
        let made = toggled(text, lines, path)?.text
        #expect(made == expected)
        #expect(made.flatMap { toggled($0, lines, path)?.text } == text)
    }

    @Test func linesKeepTheirPlacesToEachOther() {
        check("  if (a) {\n    b()\n\n  }\n", 0...3, "a.ts", "  // if (a) {\n  //   b()\n\n  // }\n")
        check("a\r\nb\r\n", 0...1, "a.js", "// a\r\n// b\r\n")
    }

    @Test func someCommentsBecomeAll() {
        #expect(toggled("// a\nb\n", 0...1, "a.ts")?.text == "// // a\n// b\n")
        #expect(toggled("//a\n  //  b\n", 0...1, "a.ts")?.text == "a\n   b\n")
    }

    @Test func everyLanguageHasItsOwn() {
        check("a: 1\n", 0...0, "ci.yml", "# a: 1\n")
        check("KEY=1\n", 0...0, ".env.local", "# KEY=1\n")
        check("dist\n", 0...0, ".gitignore", "# dist\n")
        check("a { color: red; /* x */ }\n", 0...0, "a.css", "/* a { color: red; /* x * / } */\n")
        check("a { b: c }\n", 0...0, "a.scss", "// a { b: c }\n")
        check("<p>a</p>\n", 0...0, "a.html", "<!-- <p>a</p> -->\n")
        check("select 1\n", 0...0, "a.sql", "-- select 1\n")
        check("<script>\nlet a\n</script>\n<p/>\n", 1...1, "a.vue", "<script>\n// let a\n</script>\n<p/>\n")
        check("<script>\nlet a\n</script>\n<p/>\n", 3...3, "a.vue", "<script>\nlet a\n</script>\n<!-- <p/> -->\n")
        #expect(toggled("a\n", 0...0, "a.txt") == nil)
    }

    @Test func betweenTagsItIsAnExpression() {
        let code = "const a = (\n  <div\n    id=\"a\"\n  >\n    <p>x</p>\n    {b /* c */}\n    text\n  </div>\n)\n"
        func line(_ line: Int) -> Substring? { toggled(code, line...line, "a.tsx").map { TextLines($0.text)[line] } }
        #expect(line(1) == "  // <div" && line(2) == "    // id=\"a\"" && line(0) == "// const a = (")
        #expect(line(4) == "    {/* <p>x</p> */}" && line(5) == "    {/* {b /* c * /} */}" && line(6) == "    {/* text */}")
        check(code, 4...5, "a.tsx", code.replacing("<p>x</p>", with: "{/* <p>x</p> */}").replacing("{b /* c */}", with: "{/* {b /* c * /} */}"))
        check(code, 4...4, "a.jsx", code.replacing("<p>x</p>", with: "{/* <p>x</p> */}"))
    }

    @Test func theSelectionFollows() {
        #expect(toggled("  ab\ncd\n", 0...0, "a.ts", selecting: 3..<3)?.selected == 6..<6)
        #expect(toggled("ab\ncd\n", 0...0, "a.ts", selecting: 0..<3)?.selected == 0..<6)
        #expect(toggled("// ab\ncd\n", 0...0, "a.ts", selecting: 1..<5)?.selected == 0..<2)
        #expect(toggled("  \n", 0...0, "a.ts", selecting: 2..<2)?.selected == 5..<5)
    }
}
