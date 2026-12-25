import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct WindowTypingTests {
    private let nowhere = NSRange(location: NSNotFound, length: 0)

    private func opened(_ fixture: WindowFixture) async -> ProjectWindowController {
        fixture.makeRepo(lines: 40, changing: ["a.ts": [30]])
        let controller = fixture.open(command: nil, chat: WindowFixture.noClaude)
        #expect(await waitUntil { controller.code.codeView.isEditable && !controller.code.isPreparing })
        controller.model.saveDelay = .seconds(60)
        controller.code.mode = .full
        controller.code.codeView.putCaret(on: .init(side: .new, line: 2), utf16Offset: 999)
        return controller
    }

    @Test func theTabAndTheCaretFollow() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        #expect(controller.fileTabs.shown?.isPassing == true)
        let before = view.diff?.new
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.insertText("const tea = 1", replacementRange: nowhere)
        #expect(view.diff?.new[3] == "const tea = 1" && view.caretLine?.key.line == 3 && view.caretLine?.utf16Offset == 13)
        #expect(controller.fileTabs.shown?.isPassing == false && view.diff?.hunks.count == 2)
        #expect(await waitUntil { view.colorSource?(.new, 3..<4).first?.isEmpty == false })
        while view.canUndo(true) { view.undo(nil) }
        #expect(view.diff?.new == before)
        view.redo(nil)
        #expect(view.diff?.new.count == (before?.count ?? 0) + 1)
    }

    @Test func lettersOfAnInputMethodAreReplacedUntilTheyAreFinal() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        view.insertText(" // ", replacementRange: nowhere)
        view.setMarkedText("tie", selectedRange: NSRange(location: 3, length: 0), replacementRange: nowhere)
        view.setMarkedText("ti\u{1EBF}ng", selectedRange: NSRange(location: 5, length: 0), replacementRange: nowhere)
        #expect(view.hasMarkedText() && view.markedRange().length == 5)
        view.insertText("ti\u{1EBF}ng", replacementRange: nowhere)
        #expect(!view.hasMarkedText() && view.diff?.new[2].hasSuffix(" // ti\u{1EBF}ng") == true)
    }

    @Test func linesMoveAndGoWithTheirKeys() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        let before = view.diff?.new
        view.setSelection(from: TextPosition(row: 1, utf16Offset: 0), to: TextPosition(row: 3, utf16Offset: 0))
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(view.diff?.new[1].first == " " && view.diff?.new[2].first == " " && view.diff?.new[3] == before?[3])
        view.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        #expect(view.diff?.new == before)
        view.putCaret(on: .init(side: .new, line: 2), utf16Offset: 0)
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(view.diff?.new.count == (before?.count ?? 0) - 1 && view.caretLine?.key.line == 1)
    }

    @Test func aLineIsDuplicatedAndCutWithoutASelection() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        let before = view.diff!.new
        view.putCaret(on: .init(side: .new, line: 2), utf16Offset: 1)
        view.duplicateLines(nil)
        #expect(view.diff?.new.count == before.count + 1 && view.diff?.new[3] == before[2] && view.caretLine?.key.line == 3 && view.caretLine?.utf16Offset == 1)
        view.cut(nil)
        #expect(view.diff?.new == before && NSPasteboard.general.string(forType: .string) == before[2] + "\n")
        view.putCaret(on: .init(side: .new, line: 5), utf16Offset: 1)
        view.paste(nil)
        #expect(view.diff?.new[5] == before[2] && view.diff?.new[6] == before[5])
    }

    @Test func aCommentIsMadeAndTakenAway() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        let before = view.diff!.new
        view.putCaret(on: .init(side: .new, line: 2), utf16Offset: 1)
        view.toggleComment(nil)
        #expect(view.diff?.new[2] == "// " + before[2] && view.caretLine?.key.line == 3 && view.caretLine?.utf16Offset == 1)
        view.undo(nil)
        #expect(view.diff?.new == before)
        view.setSelection(from: TextPosition(row: 1, utf16Offset: 0), to: TextPosition(row: 3, utf16Offset: 0))
        view.toggleComment(nil)
        #expect(view.diff?.new[1].hasPrefix("// ") == true && view.diff?.new[2].hasPrefix("// ") == true && view.diff?.new[3] == before[3])
        view.toggleComment(nil)
        #expect(view.diff?.new == before)
    }

    @Test func removedLinesCannotBeTypedIn() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        controller.code.mode = .unified
        let before = view.diff?.new
        guard let row = view.rows.firstIndex(where: { if case .removed = $0 { true } else { false } }) else { Issue.record("no removed line"); return }
        view.moveCaret(toRow: row)
        #expect(view.editedRange == nil)
        view.insertText("x", replacementRange: nowhere)
        #expect(view.diff?.new == before)
    }
}
