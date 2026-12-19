import AppKit
import Foundation
import SwiftTerm
import Testing
@testable import VibeDiff

/// Programs in the terminal may put text on the clipboard (OSC 52), but not ask for what is on it.
@Suite(.serialized)
struct TerminalClipboardTests {
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @Test func aProgramInTheTerminalCannotReadTheClipboard() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        copy("invented secret")
        // Waits two seconds for an answer, as raw input.
        fixture.open(command: #"sh -c 'stty -icanon -echo min 0 time 20; printf "\033]52;c;?\a"; dd of=reply bs=4096 count=1 2>/dev/null; touch marker'"#)
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) })
        let reply = try? String(contentsOf: fixture.folder.appendingPathComponent("reply"), encoding: .utf8)
        #expect(reply == "")
    }

    @Test func aProgramInTheTerminalCanCopy() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        copy("before")
        fixture.open(command: #"sh -c 'printf "\033]52;c;aW52ZW50ZWQgdGV4dA==\a"'"#)
        #expect(await waitUntil { NSPasteboard.general.string(forType: .string) == "invented text" })
    }

    /// The size goes the same way as the clipboard, through the delegate of the view.
    @Test func theShellLearnsANewSizeOfThePane() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { shellStarted(controller) })
        let terminal = try #require(controller.terminal.terminalView)
        guard case .success(.some(let descriptor)) = terminal.process.duplicatePrimaryDescriptor() else {
            Issue.record("no terminal device")
            return
        }
        defer { close(descriptor) }
        func rows() -> UInt16 {
            var size = winsize()
            _ = ioctl(descriptor, TIOCGWINSZ, &size)
            return size.ws_row
        }
        let before = rows()
        let split = controller.codeArea.splitView
        split.setPosition(split.bounds.height - 110, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        #expect(await waitUntil { rows() > 0 && rows() < before })
    }

    /// The delegate of the view also gets links and titles.
    @Test func linksOpenOnlyOnAClickAndATitleChangesNothing() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        nonisolated(unsafe) var opened: [URL] = []
        let method = try #require(class_getInstanceMethod(NSWorkspace.self, NSSelectorFromString("openURL:")))
        let record: @convention(block) (AnyObject, NSURL) -> Bool = { _, url in
            opened.append(url as URL)
            return true
        }
        let original = method_setImplementation(method, imp_implementationWithBlock(record))
        defer { method_setImplementation(method, original) }

        let controller = fixture.open(command: #"printf "\033[2J\033[H\033]2;other title\a\033]8;;https://example.com/a\a%s\033]8;;\a\n" "LINKLINKLINK"; touch marker; sleep 100"#)
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) })
        await pump(0.5)
        #expect(opened.isEmpty && controller.window?.title == fixture.folder.lastPathComponent)

        let terminal = try #require(controller.terminal.terminalView)
        let point = terminal.convert(NSPoint(x: 30, y: terminal.isFlipped ? 8 : terminal.bounds.maxY - 8), to: nil)
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: pressure))
            type == .leftMouseDown ? terminal.mouseDown(with: event) : terminal.mouseUp(with: event)
        }
        #expect(await waitUntil(3) { opened.map(\.absoluteString) == ["https://example.com/a"] })
    }
}
