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
        controller.window?.setContentSize(NSSize(width: 1100, height: 520))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { rows() > 0 && rows() < before })
    }
}
