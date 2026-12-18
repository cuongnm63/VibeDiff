import Testing
@testable import VibeDiffCore

struct MarkdownDocumentTests {
    private typealias Block = MarkdownDocument.Block

    private func plain(_ inlines: [MarkdownDocument.Inline]) -> String {
        inlines.map {
            switch $0 {
            case .text(let text, _), .link(let text, _): text
            case .lineBreak: "\n"
            }
        }.joined()
    }

    @Test func headingsAndInlineStyles() {
        let document = MarkdownDocument(markdown: "# Title\n\nSome *em*, **strong**, `code`, ~~gone~~.")
        #expect(document.blocks.count == 2)
        #expect(document.blocks[0] == Block(kind: .heading(1), inlines: [.text("Title", [])], quoteDepth: 0))
        #expect(document.blocks[1].kind == .paragraph)
        #expect(document.blocks[1].inlines == [
            .text("Some ", []), .text("em", .emphasis), .text(", ", []), .text("strong", .strong), .text(", ", []),
            .text("code", .code), .text(", ", []), .text("gone", .strikethrough), .text(".", []),
        ])
    }

    @Test func lists() {
        let document = MarkdownDocument(markdown: "- a\n- b\n  1. c")
        #expect(document.blocks.map(\.kind) == [
            .listItem(depth: 0, marker: "\u{2022}"), .listItem(depth: 0, marker: "\u{2022}"), .listItem(depth: 1, marker: "1."),
        ])
        #expect(document.blocks.map { plain($0.inlines) } == ["a", "b", "c"])
        #expect(MarkdownDocument(markdown: "3. x\n4. y").blocks.map(\.kind) == [
            .listItem(depth: 0, marker: "3."), .listItem(depth: 0, marker: "4."),
        ])
        let continued = MarkdownDocument(markdown: "1. x\n\n   more of x")
        #expect(continued.blocks.map(\.kind) == [.listItem(depth: 0, marker: "1."), .listItem(depth: 0, marker: "")])
    }

    @Test func codeBlocks() {
        #expect(MarkdownDocument(markdown: "```ts\nconst a = 1\n```").blocks == [
            Block(kind: .code(language: "ts", text: "const a = 1"), inlines: [], quoteDepth: 0),
        ])
        #expect(MarkdownDocument(markdown: "```js\nlet x").blocks.map(\.kind) == [.code(language: "js", text: "let x")])
        #expect(MarkdownDocument(markdown: "```\nplain\n```").blocks.map(\.kind) == [.code(language: nil, text: "plain")])
    }

    @Test func tables() {
        let document = MarkdownDocument(markdown: "| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(document.blocks.count == 1)
        guard case .table(let header, let rows) = document.blocks.first?.kind else {
            Issue.record("not a table: \(document.blocks)")
            return
        }
        #expect(header.map(plain) == ["a", "b"])
        #expect(rows.map { $0.map(plain) } == [["1", "2"]])
        // A short row is filled up to the header's columns.
        guard case .table(_, let short) = MarkdownDocument(markdown: "| a | b |\n|---|---|\n| 1 |").blocks.first?.kind else {
            Issue.record("not a table")
            return
        }
        #expect(short.map { $0.map(plain) } == [["1", ""]])
    }

    @Test func quotesLinksRules() {
        #expect(MarkdownDocument(markdown: "> q").blocks == [Block(kind: .paragraph, inlines: [.text("q", [])], quoteDepth: 1)])
        #expect(MarkdownDocument(markdown: "[x](https://example.com)").blocks.first?.inlines == [.link("x", url: "https://example.com")])
        #expect(MarkdownDocument(markdown: "a\n\n---\n\nb").blocks.map(\.kind) == [.paragraph, .rule, .paragraph])
    }

    @Test func keepsVietnamese() {
        #expect(MarkdownDocument(markdown: "Đường **đi**").blocks.first?.inlines == [.text("Đường ", []), .text("đi", .strong)])
    }

    @Test func breaksAndImages() {
        #expect(MarkdownDocument(markdown: "one\ntwo  \nthree").blocks.first?.inlines == [.text("one two", []), .lineBreak, .text("three", [])])
        #expect(MarkdownDocument(markdown: "![a cat](https://example.com/c.png)").blocks.first?.inlines == [.text("a cat", [])])
    }

    @Test func languageHints() {
        #expect(Language(markdownHint: "TS") == .typescript)
        #expect(Language(markdownHint: "jsonc") == .json)
        #expect(Language(markdownHint: "tsx") == .tsx)
        #expect(Language(markdownHint: "javascript") == .javascript)
        #expect(Language(markdownHint: "python") == nil)
    }
}
