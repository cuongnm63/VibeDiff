import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct StickyLinesTests {
    /// `outer` from line 2 to 64, in it `inner` from 10 to 32, then `last` from 66 to 99.
    private static let text: String = {
        func steps(_ range: Range<Int>, _ indent: String) -> String { range.map { "\(indent)step\($0)();\n" }.joined() }
        return "import a from 'a';\n\nexport const outer = () => {\n" + steps(3..<10, "  ") + "  const inner = () => {\n" + steps(11..<32, "    ") + "  };\n" + steps(33..<64, "  ")
            + "};\n\nfunction last() {\n" + steps(67..<99, "  ") + "}\n" + steps(100..<140, "")
    }()

    private func opened(changed: Int = 50, mode: DiffMode = .full, height: CGFloat = 400) async -> CodeFixture {
        let fixture = CodeFixture(height: height), old = Self.text.replacingOccurrences(of: "step\(changed)()", with: "old()")
        fixture.controller.mode = mode
        fixture.show(FileDiff(old: TextLines(old), new: TextLines(Self.text), hunks: [Hunk(old: changed..<(changed + 1), new: changed..<(changed + 1))]), path: "a.ts")
        #expect(await waitUntil { fixture.codeView.scopes.map(\.name) == ["outer", "inner", "last"] })
        return fixture
    }

    @Test func theFunctionsAroundTheTopStay() async {
        let fixture = await opened(), view = fixture.codeView, height = view.lineHeight, sticky = fixture.controller.sticky
        func at(_ line: Int, _ offset: CGFloat = 0) -> [CodeView.StickyLine] {
            view.scrollTo(y: view.top(ofRow: line) + offset)
            return sticky.lines
        }
        #expect(at(0).isEmpty && at(2).isEmpty)
        #expect(at(5) == [.init(line: 2, y: 0)])
        // The inner one as soon as it would go below the outer one.
        #expect(at(9).count == 1 && at(9, 4) == [.init(line: 2, y: 0), .init(line: 10, y: height)])
        #expect(at(20).map(\.line) == [2, 10])
        // Its end pushes it out, below the outer one.
        #expect(at(31, 5) == [.init(line: 2, y: 0), .init(line: 10, y: height - 5)] && at(32) == [.init(line: 2, y: 0)])
        #expect(at(64, 6) == [.init(line: 2, y: -6)] && at(65).isEmpty && at(80) == [.init(line: 66, y: 0)] && at(110).isEmpty)
    }

    @Test func aClickGoesThereAndTheWheelGoesOn() async {
        let fixture = await opened(), view = fixture.codeView, sticky = fixture.controller.sticky
        view.scrollTo(y: view.top(ofRow: 20))
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        func hit(_ y: CGFloat) -> NSView? { sticky.hitTest(sticky.superview!.convert(NSPoint(x: 200, y: y), from: sticky)) }
        #expect(hit(view.lineHeight * 1.5) === sticky && hit(view.lineHeight * 2.5) == nil)
        let point = sticky.convert(NSPoint(x: 200, y: view.lineHeight * 1.5), to: nil)
        sticky.mouseDown(with: fixture.mouse(.leftMouseDown, point))
        // Right below the outer one, which stays.
        #expect(view.visibleRect.minY == view.top(ofRow: 9) && sticky.lines.map(\.line) == [2] && view.caretLine?.key.line == 10)
    }

    @Test func theCaretIsNeverBehindThem() async {
        let fixture = await opened(), view = fixture.codeView
        fixture.window.makeFirstResponder(view)
        view.scrollTo(y: view.top(ofRow: 20))
        view.moveCaret(toRow: 23)
        for _ in 0..<6 { fixture.key(126) }
        let covered = CGFloat(fixture.controller.sticky.lines.count) * view.lineHeight
        #expect(view.caretLine?.key.line == 17 && view.top(ofRow: 17) >= view.visibleRect.minY + covered)
    }

    @Test(arguments: [DiffMode.unified, .split]) func alsoForWhatAFoldHides(mode: DiffMode) async {
        let fixture = await opened(mode: mode, height: 120), view = fixture.codeView
        // The beginning is in a fold; it can still be drawn.
        view.scrollTo(y: view.lineHeight + 1)
        #expect(fixture.controller.sticky.lines == [.init(line: 2, y: 0)] && view.displayLine(ofNew: 2)?.length == Self.text.split(separator: "\n", omittingEmptySubsequences: false)[2].utf16.count)
        fixture.controller.sticky.onChoose(2)
        #expect(view.rows.contains { $0.newLine == 2 } && view.caretLine?.key.line == 2)
    }

    @Test func itSaysWhoWroteThem() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.git(["init", "-q", "-b", "main"])
        fixture.write("a.ts", Self.text)
        fixture.git(["add", "-A"])
        fixture.git(["commit", "-q", "-m", "Start"])
        let controller = fixture.open(command: nil), view = controller.code.codeView
        controller.model.start()
        #expect(await waitUntil { controller.model.hasList })
        controller.openFile("a.ts", line: nil)
        #expect(await waitUntil { view.scopes.count == 3 })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        view.scrollTo(y: view.top(ofRow: 20))
        #expect(await waitUntil { controller.code.sticky.authors == [2: "Test User", 10: "Test User"] })
    }
}
