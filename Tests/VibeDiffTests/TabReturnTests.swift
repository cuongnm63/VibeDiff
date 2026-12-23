import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct TabReturnTests {
    private func opened(_ fixture: WindowFixture) async -> ProjectWindowController {
        fixture.makeRepo(lines: 400, changing: ["a.ts": [30], "b.ts": [30]])
        let controller = fixture.open(command: nil, chat: WindowFixture.noClaude)
        #expect(await waitUntil { controller.model.files.count == 2 && controller.code.isShowingCode })
        controller.model.keepSelection()
        return controller
    }

    private func show(_ path: String, _ controller: ProjectWindowController) async {
        controller.changes.list.onOpen(TreeRow(id: path, name: path))
        #expect(await waitUntil { controller.code.typedDiff(of: controller.model.selection!) != nil && controller.code.syntax.hasTrees })
    }

    @Test func aTabComesBackAtOnceAsItWas() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), view = controller.code.codeView
        await show("a.ts", controller)
        controller.code.mode = .full
        view.scrollToRow(200)
        view.putCaret(on: .init(side: .new, line: 203), utf16Offset: 2)
        let top = view.visibleRect.minY, text = view.visibleText
        await show("b.ts", controller)
        controller.fileTabs.choose("a.ts")
        // Without a wait: nothing was asked for.
        #expect(controller.code.isShowingCode && view.visibleText == text && view.visibleRect.minY == top)
        #expect(controller.code.syntax.hasTrees && view.caretLine?.key.line == 203 && view.caretLine?.utf16Offset == 2)
    }

    @Test func anotherTextOnDiskIsNotShownAsItWas() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        await show("a.ts", controller)
        let folder = try #require(controller.model.root)
        await show("b.ts", controller)
        try "const other = 1\n".write(to: folder.appendingPathComponent("a.ts"), atomically: true, encoding: .utf8)
        controller.fileTabs.choose("a.ts")
        #expect(controller.model.loaded == nil)
        #expect(await waitUntil { controller.code.codeView.diff?.new.text == "const other = 1\n" })
    }
}
