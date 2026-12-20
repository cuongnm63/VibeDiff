import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct MarkdownPageTests {
    private static let text = "---\ntitle: Shop\n---\n# Coffee shop\n\nOpen **every** day, see [the site](https://example.com).\n\n- beans\n- milk\n\n```ts\nconst a = 1;\n```\n"

    @Test func anUnchangedFileIsAPage() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("README.md", Self.text)
        fixture.makeRepo(changing: ["a.ts": [3]])
        let controller = fixture.open(command: nil), code = controller.code
        #expect(await waitUntil { code.isShowingCode })
        #expect(code.page == nil && code.pageButton.isHidden)
        controller.openFile("README.md", line: nil)
        #expect(await waitUntil { code.page?.textView.string.contains("Coffee shop") == true })
        let page = try #require(code.page), shown = page.textView.string
        #expect(!shown.contains("**") && !shown.contains("# Coffee") && shown.contains("\u{2022}\tbeans") && shown.contains("title: Shop") && page.textView.textLayoutManager != nil)
        #expect(controller.window?.firstResponder === page.textView && code.pageButton.isOpen)

        // What is written meanwhile shows up, and the text is a click away.
        fixture.write("README.md", Self.text + "\nNew line\n")
        #expect(await waitUntil { controller.model.files.contains { $0.path == "README.md" } })
        // Now the changes come first.
        #expect(await waitUntil { code.page == nil && !code.pageButton.isHidden && code.codeView.visibleText.contains("New line") })
        click(code.pageButton)
        #expect(await waitUntil { code.page?.textView.string.contains("New line") == true })
        click(code.pageButton)
        #expect(code.page == nil && controller.window?.firstResponder === code.codeView)
        click(code.pageButton)
        // Find looks in the text, and a line is one of the text.
        code.openFind()
        #expect(code.page == nil)
        click(code.pageButton)
        controller.openFile("README.md", line: 4)
        #expect(await waitUntil { code.page == nil && code.codeView.markedLine?.line == 3 })
        controller.openFile("a.ts", line: nil)
        #expect(await waitUntil { code.headerPath == "a.ts" && code.page == nil && code.pageButton.isHidden })
    }

    @Test func aFileAfterAPageIsThere() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("README.md", Self.text)
        fixture.write(".env", "PORT=3000\nNAME=shop\n")
        fixture.makeRepo(changing: ["a.ts": [3]])
        let controller = fixture.open(command: nil), code = controller.code
        #expect(await waitUntil { controller.model.hasList })
        controller.openFile("README.md", line: nil)
        #expect(await waitUntil { code.page != nil })
        controller.openFile(".env", line: nil)
        #expect(await waitUntil { code.page == nil && code.codeView.rows.count == 2 && code.codeView.visibleText == "PORT=3000\nNAME=shop" })
    }

    /// Such as a lock file.
    @Test func aLargeFileGetsItsColorsLater() async {
        let colors = SyntaxColors(), text = TextLines(String(repeating: "name: shop\n", count: 8_000)), diff = FileDiff(old: text, new: text, hunks: [])
        var news = 0, shown = 0
        colors.onChange = { news += 1 }
        colors.prepare(diff: diff, path: "lock.yaml", oldPath: nil) { shown += 1 }
        #expect(shown == 1 && colors.colors(side: .new, lines: 7_000..<7_001).isEmpty)
        #expect(await waitUntil { news == 1 })
        #expect(colors.colors(side: .new, lines: 7_000..<7_001).first?.map(\.color) == [Theme.property, Theme.string])
        // One that is left before they are there gets none.
        colors.prepare(diff: diff, path: "other.yaml", oldPath: nil) {}
        colors.clear()
        await pump(0.3)
        #expect(news == 1 && colors.colors(side: .new, lines: 0..<1).isEmpty)
    }

    @Test func environmentFilesHaveColors() async {
        let fixture = CodeFixture()
        fixture.show(FileDiff(old: TextLines("A=1\n"), new: TextLines("A=2\n"), hunks: [Hunk(old: 0..<1, new: 0..<1)]), path: ".env")
        for side in [LineSide.old, .new] { #expect(fixture.codeView.colorSource?(side, 0..<1).first?.map(\.color) == [Theme.property, Theme.number]) }
    }
}
