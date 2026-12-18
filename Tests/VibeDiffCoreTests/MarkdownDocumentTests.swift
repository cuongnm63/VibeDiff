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

    private func cut(_ text: String) -> String? {
        MarkdownDocument.Split(text[...]).offset.map { String(text.utf8.dropFirst($0))! }
    }

    @Test func splitsOnlyWhereBlocksCannotContinue() {
        #expect(cut("a\n\nb\n\nc") == "b\n\nc")
        #expect(cut("a\n\nb\n\nc\n") == "c\n")
        #expect(cut("a\n\nb") == nil)
        #expect(cut("```\na\n\nb\n") == nil)
        #expect(cut("```\na\n```\n\nb\n") == "b\n")
        #expect(cut("~~~~\na\n```\n\nb\n") == nil)
        #expect(cut("- a\n\n- b\n") == nil)
        #expect(cut("1. a\n\n2) b\n") == nil)
        #expect(cut("- a\n\n  b\n") == nil)
        #expect(cut("- a\n\nb\n") == "b\n")
        #expect(cut("a\n\n---\n") == "---\n")
        #expect(cut("<!--\n\nb\n\nc\n") == nil)
        #expect(cut("Đường\n\n| a |\n") == "| a |\n")
        #expect(MarkdownDocument.Split("a\n\n[x]: https://example.com\n\nb\n"[...]).allowed == false)
        #expect(MarkdownDocument.Split("```ts\nlet a"[...]).fenceOpenAtEnd)
        #expect(!MarkdownDocument.Split("```ts\nlet a\n```"[...]).fenceOpenAtEnd)
    }

    @Test func cutDocumentsParseAsTheWhole() {
        let documents = [
            "# Title\n\nSome *em* text.\n\n- a\n- b\n\n  more of b\n\nAfter the list.\n\n```ts\nconst a = 1\n\nconst b = 2\n```\n\nEnd.\n",
            "Đường **đi** dài.\n\n> quoted\n> still\n\nTiếp theo.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n3. three\n4. four\n\nĐoạn cuối\n",
            "Text\n\n    indented code\n\n    more\n\nplain\n\n---\n\nlast\n\n```js\nunclosed\n\nstill code",
        ]
        // A cut found in any prefix, as while streaming, must hold for the whole document.
        for document in documents {
            let whole = MarkdownDocument(markdown: document).blocks
            var cuts = Set<Int>()
            for length in 1...document.utf8.count {
                guard let prefix = String(document.utf8.prefix(length)),
                      let offset = MarkdownDocument.Split(prefix[...]).offset else { continue }
                cuts.insert(offset)
            }
            #expect(cuts.count >= 3, "\(document)")
            for offset in cuts {
                let head = String(document.utf8.prefix(offset))!, tail = String(document.utf8.dropFirst(offset))!
                let blocks = MarkdownDocument(markdown: head).blocks + MarkdownDocument(markdown: tail).blocks
                #expect(blocks == whole, "cut at \(offset): \(tail.prefix(20))")
            }
        }
    }

    @Test func languageHints() {
        #expect(Language(markdownHint: "TS") == .typescript)
        #expect(Language(markdownHint: "jsonc") == .json)
        #expect(Language(markdownHint: "tsx") == .tsx)
        #expect(Language(markdownHint: "javascript") == .javascript)
        #expect(Language(markdownHint: "python") == nil)
    }
}
