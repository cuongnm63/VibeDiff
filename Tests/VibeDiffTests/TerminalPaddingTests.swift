import AppKit
import Foundation
import Testing
@testable import VibeDiff

@Suite(.serialized)
struct TerminalPaddingTests {
    private func srgb(_ color: NSColor) -> [CGFloat] {
        let converted = color.usingColorSpace(.sRGB) ?? color
        return [converted.redComponent, converted.greenComponent, converted.blueComponent]
    }

    private func check(_ controller: ProjectWindowController) {
        guard let terminal = controller.terminal.terminalView, let host = terminal.superview else {
            Issue.record("no terminal view")
            return
        }
        let frame = host.convert(terminal.frame, from: terminal.superview)
        #expect(frame.minX == 8)
        let top = host.isFlipped ? frame.minY : host.bounds.maxY - frame.maxY
        #expect(top == 6)
        let background = host.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }
        #expect(background.map(srgb) == srgb(terminal.nativeBackgroundColor))
    }

    @Test func terminalHasSpaceOnTheLeftAndTopInItsOwnBackground() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.terminal.terminalView != nil })
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            controller.window?.appearance = NSAppearance(named: name)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            check(controller)
        }
        controller.window?.setContentSize(NSSize(width: 1100, height: 700))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        check(controller)
    }
}
