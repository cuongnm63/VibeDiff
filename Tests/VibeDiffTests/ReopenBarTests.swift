import AppKit
import Testing
@testable import VibeDiff

@Suite(.serialized)
struct ReopenBarTests {
    private func button(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Reopen Terminal" { return button }
        for subview in view.subviews { if let found = button(in: subview) { return found } }
        return nil
    }

    @Test func barSpansTheTerminalPane() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "exit")
        #expect(await waitUntil { controller.terminal.isReopenBarVisible })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let pane = controller.terminal.view
        let bar = try #require(button(in: pane)?.superview)
        let frame = pane.convert(bar.bounds, from: bar)
        #expect(frame.minX == 0)
        #expect(frame.width == pane.bounds.width)
        #expect(pane.bounds.width > 200)

        controller.window?.setContentSize(NSSize(width: 1100, height: 700))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let resized = pane.convert(bar.bounds, from: bar)
        #expect(resized.minX == 0)
        #expect(resized.width == pane.bounds.width)
    }
}
