import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct CodeBlocksTests {
    /// 0 `one {`, 1-3 its body with a block, 4 `}`, 5 empty, 6 `two {`, 7 its body, 8 `}`, 9 a last line.
    private let code = ["function one() {", "  if (a) {", "    b();", "  }", "}", "", "function two() {", "  c();", "}", "done();"]

    private func text(_ lines: [String]) -> String { lines.map { $0 + "\n" }.joined() }

    /// Shown in full file mode; `old` is the version before.
    private func shown(old: [String]? = nil, _ hunks: [Hunk] = [Hunk(old: 9..<10, new: 9..<10)], mode: DiffMode = .full) async -> CodeFixture {
        let fixture = CodeFixture()
        fixture.controller.mode = mode
        fixture.show(FileDiff(old: TextLines(text(old ?? code.dropLast() + ["end();"])), new: TextLines(text(code)), hunks: hunks), path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.blocks.isEmpty })
        return fixture
    }

    private func lines(_ fixture: CodeFixture) -> [Int] { fixture.codeView.rows.compactMap(\.newLine) }

    private func press(_ fixture: CodeFixture, _ point: NSPoint) {
        fixture.click(fixture.codeView.convert(point, to: nil))
    }

    private func arrow(_ fixture: CodeFixture, row: Int) -> NSPoint {
        NSPoint(x: fixture.codeView.textOrigin - CodeView.textInset - 7, y: (CGFloat(row) + 0.5) * fixture.codeView.lineHeight)
    }

    @Test func theArrowClosesAndOpens() async throws {
        let fixture = await shown()
        let view = fixture.codeView
        #expect(view.blocks.keys.sorted() == [0, 1, 6])
        press(fixture, arrow(fixture, row: 0))
        #expect(lines(fixture) == [0, 5, 6, 7, 8, 9])
        let end = try #require(view.lineEnd(0, in: view.columns[0]))
        #expect(end.chip != nil && end.tail != nil)
        // The text in its place opens it too, and nothing else on the line does.
        press(fixture, NSPoint(x: view.textOrigin + 5, y: 5))
        #expect(lines(fixture).count == 6)
        press(fixture, NSPoint(x: end.chip!.area.midX, y: end.chip!.area.midY))
        #expect(lines(fixture) == Array(0..<10))
        // No arrow, no effect.
        press(fixture, arrow(fixture, row: 2))
        #expect(lines(fixture) == Array(0..<10))
    }

    @Test func allFunctionsAndBack() async {
        let fixture = await shown()
        fixture.controller.collapseAll()
        #expect(lines(fixture) == [0, 5, 6, 9] && fixture.controller.hasCollapsed)
        fixture.controller.expandAll()
        #expect(lines(fixture) == Array(0..<10) && !fixture.controller.hasCollapsed)
    }

    @Test func theKeysWorkFromTheClickedLineOutwards() async {
        let fixture = await shown()
        press(fixture, NSPoint(x: fixture.codeView.textOrigin + 5, y: 2.5 * fixture.codeView.lineHeight))
        fixture.controller.collapseAtSelection()
        #expect(lines(fixture) == [0, 1, 4, 5, 6, 7, 8, 9])
        fixture.controller.collapseAtSelection()
        #expect(lines(fixture) == [0, 5, 6, 7, 8, 9])
        // What was closed inside is still closed.
        fixture.controller.expandAtSelection()
        #expect(lines(fixture) == [0, 1, 4, 5, 6, 7, 8, 9])
    }

    @Test func steppingOpensABlockWithAChange() async throws {
        // Line 2 is new, and something was removed above line 7.
        var old = code
        old[2] = "    x();"
        old.insert("  gone();", at: 7)
        let fixture = await shown(old: old, [Hunk(old: 2..<3, new: 2..<3), Hunk(old: 7..<8, new: 7..<7)])
        let view = fixture.codeView
        fixture.controller.collapseAll()
        #expect(view.layout.blocks[0]?.hasChanges == true && view.layout.blocks[2]?.hasChanges == true)
        #expect(fixture.controller.step(.next))
        #expect(lines(fixture) == [0, 1, 2, 3, 4, 5, 6, 9] && view.markedChange == 2..<3)
        #expect(fixture.controller.step(.next))
        #expect(lines(fixture) == Array(0..<10) && view.markedChange == 7..<7)
        #expect(!fixture.controller.step(.next))
        fixture.controller.toggleBlock(header: 0)
        #expect(view.markedChange == 3..<3 && view.deletions == [3])
        #expect(fixture.controller.step(.previous))
        #expect(lines(fixture) == Array(0..<10) && view.markedChange == 2..<3)
    }

    @Test(arguments: DiffMode.allCases) func everyModeKeepsWhatIsClosed(mode: DiffMode) async {
        let fixture = await shown(mode: mode)
        fixture.controller.collapseAll()
        let closed = lines(fixture)
        #expect(closed.contains(6) && !closed.contains(7))
        for next in DiffMode.allCases {
            fixture.controller.mode = next
            #expect(!lines(fixture).contains(7) && fixture.codeView.layout.blocks.values.contains { $0.lines == 7..<9 })
        }
    }

    @Test func anEditKeepsTheBlockClosed() async {
        let fixture = await shown()
        fixture.controller.toggleBlock(header: 6)
        var new = code
        new[7] = "  c(1);"
        new.insert("  d();", at: 8)
        new.insert("import x;", at: 0)
        fixture.show(FileDiff(old: TextLines(text(code)), new: TextLines(text(new)), hunks: [Hunk(old: 0..<0, new: 0..<1), Hunk(old: 7..<8, new: 8..<10)]), path: "a.ts")
        #expect(await waitUntil { fixture.codeView.diff?.new.count == 12 })
        #expect(await waitUntil { lines(fixture) == [0, 1, 2, 3, 4, 5, 6, 7, 11] })
        // Gone with its function.
        fixture.show(FileDiff(old: TextLines(text(code)), new: TextLines("done();\n"), hunks: [Hunk(old: 0..<9, new: 0..<0)]), path: "a.ts")
        #expect(await waitUntil { fixture.codeView.diff?.new.count == 1 })
        #expect(await waitUntil { !fixture.controller.hasCollapsed })
    }

    @Test func findOpensABlock() async {
        let fixture = await shown()
        fixture.controller.collapseAll()
        fixture.controller.openFind()
        fixture.controller.findTextChanged("c()")
        #expect(lines(fixture) == [0, 5, 6, 7, 8, 9])
        #expect(fixture.controller.shownRow(of: fixture.controller.find.currentMatch!) == 3)
    }

    @Test func copyTakesTheHiddenLines() async {
        let fixture = await shown()
        let view = fixture.codeView
        fixture.controller.toggleBlock(header: 6)
        view.setSelection(from: TextPosition(row: 5, utf16Offset: 0), to: TextPosition(row: 7, utf16Offset: 4))
        #expect(view.selectedString == "\nfunction two() {\n  c();\n}\ndone")
        view.setSelection(from: TextPosition(row: 6, utf16Offset: 0), to: TextPosition(row: 6, utf16Offset: 16))
        #expect(view.selectedString == "function two() {\n  c();\n}")
        #expect(view.selectedCode?.lines == 7...9)
        view.setSelection(from: TextPosition(row: 6, utf16Offset: 0), to: TextPosition(row: 6, utf16Offset: 8))
        #expect(view.selectedString == "function")
    }
}

@Suite(.serialized) @MainActor
struct UsagesPaneTests {
    private func opened() -> (WindowFixture, ProjectWindowController) {
        let fixture = WindowFixture()
        fixture.makeRepo(changing: ["old.ts": [1]])
        fixture.write("cart.ts", "export function total() {\n  return 1;\n}\nexport function unused() {}\n")
        fixture.write("pay.ts", "import { total } from './cart';\nexport function pay() {\n  return total();\n}\n")
        let controller = fixture.open(command: nil)
        controller.model.start()
        return (fixture, controller)
    }

    private func descendants(of view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { descendants(of: $0) } }

    @Test func showsWhoCallsIt() async throws {
        let (fixture, controller) = opened()
        defer { fixture.tearDown() }
        let view = controller.code.codeView
        controller.code.usageCounter.delay = { _ in .milliseconds(50) }
        #expect(await waitUntil { controller.model.unversioned.count == 2 })
        controller.openFile("cart.ts", line: nil)
        // Said without a click, and only where there is something to list.
        #expect(await waitUntil { view.usageHints == [0: "1 usage"] && view.gapRows == [0] })
        view.askAuthor(of: .init(key: .init(side: .new, line: 0), column: nil))
        #expect(await waitUntil { view.lineNote?.text == "Not committed yet" })
        // The name of the one that nothing uses is gray, and only that.
        func colors(_ line: Int) -> [ColoredRange] { view.colorSource?(.new, line..<(line + 1)).first ?? [] }
        #expect(colors(3).last == ColoredRange(range: 16..<22, color: Theme.unused) && !colors(0).contains { $0.color === Theme.unused })
        let area = try #require(view.usageHint(0, in: view.columns[0])?.area), note = try #require(view.note(0, in: view.columns[0])?.area)
        #expect(area.maxY == view.top(ofRow: 0) && note.minY == view.top(ofRow: 0))
        #expect(view.spot(at: NSPoint(x: area.midX, y: area.midY)) == .usages(line: 0, area: area))
        view.onShowUsages?(0, area)
        let list = try #require(controller.dropdown?.list)
        #expect(list.shown.map(\.title) == ["return total();"] && list.shown[0].detail == "pay  \u{00B7}  pay.ts:3")
        // Nothing is marked until the pointer is on it.
        #expect(list.selected == nil && list.shown[0].code == .init(language: .typescript, name: "total"))
        list.hover(0)
        #expect(list.selected != nil)
        list.hover(-1)
        #expect(list.selected == nil)
        list.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.selected == list.shown[0])
        let title = (list.table.view(atColumn: 0, row: 0, makeIfNecessary: true).map { descendants(of: $0) } ?? []).first { $0.stringValue == "return total();" }
        let keyword = title?.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(keyword === Theme.keyword)
        list.onChoose(list.shown[0])
        #expect(controller.dropdown?.isVisible != true && controller.model.selection?.path == "pay.ts")
        #expect(await waitUntil { view.markedLine == CodeView.LineKey(side: .new, line: 2) })

        // A change in another file counts without a change to this one.
        controller.openFile("cart.ts", line: nil)
        #expect(await waitUntil { view.usageHints[0] == "1 usage" })
        fixture.write("pay.ts", "import { total } from './cart';\nexport function pay() {\n  return total() + total();\n}\n")
        #expect(await waitUntil { view.usageHints[0] == "2 usages" })
        // Used for the first time, it gets its color back.
        fixture.write("pay.ts", "import { unused } from './cart';\nunused();\n")
        #expect(await waitUntil { view.usageHints == [3: "1 usage"] && colors(0).last?.color === Theme.unused && colors(3).last?.color !== Theme.unused })
    }
}
