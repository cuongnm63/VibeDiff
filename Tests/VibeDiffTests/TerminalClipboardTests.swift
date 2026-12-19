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
        let browser = try Browser()
        defer { browser.tearDown() }
        let controller = fixture.open(command: #"printf "\033[2J\033[H\033]2;other title\a\033]8;;https://example.com/a\a%s\033]8;;\a\n" "LINKLINKLINK"; touch marker; sleep 100"#)
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) })
        await pump(0.5)
        #expect(browser.opened.isEmpty && controller.window?.title == fixture.folder.lastPathComponent)

        click(try #require(controller.terminal.terminalView), x: 30, .command)
        #expect(await waitUntil(3) { browser.opened.map(\.absoluteString) == ["https://example.com/a"] })
    }

    private func shown(_ fixture: WindowFixture, _ lines: [String], mode: String = "") async -> (ProjectWindowController, LocalProcessTerminalView?) {
        fixture.write("out", lines.joined(separator: "\n") + "\n")
        fixture.makeRepo(changing: ["a.ts": [3], "src/cart.ts": [3]])
        let controller = fixture.open(command: #"mkdir -p sub; cd sub; printf '\#(mode)\033[2J\033[H'; cat ../out; touch ../marker; sleep 100"#)
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) && controller.model.root != nil })
        await pump(0.5)
        return (controller, controller.terminal.terminalView)
    }

    private func click(_ terminal: LocalProcessTerminalView, x: CGFloat, row: Int = 0, _ flags: NSEvent.ModifierFlags = [], count: Int = 1, to end: CGFloat? = nil) {
        let font = terminal.font, height = ceil(font.ascender - font.descender + font.leading)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            let y = (CGFloat(row) + 0.5) * height
            let point = terminal.convert(NSPoint(x: x, y: terminal.isFlipped ? y : terminal.bounds.maxY - y), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: terminal.window!.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        terminal.mouseDown(with: event(.leftMouseDown, x))
        if let end { terminal.mouseDragged(with: event(.leftMouseDragged, end)) }
        terminal.mouseUp(with: event(.leftMouseUp, end ?? x))
    }

    @Test func aClickOpensAnAddressOnce() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let browser = try Browser()
        defer { browser.tearDown() }
        let (_, view) = await shown(fixture, ["https://example.com/a", "plain text"])
        let terminal = try #require(view)
        click(terminal, x: 20, row: 1)
        click(terminal, x: 20, to: 90)
        #expect(terminal.getSelection()?.isEmpty == false && browser.opened.isEmpty)
        for flags in [NSEvent.ModifierFlags.shift, .option] { click(terminal, x: 20, flags) }
        #expect(browser.opened.isEmpty)
        click(terminal, x: 20)
        click(terminal, x: 20, count: 2)
        #expect(browser.opened.map(\.absoluteString) == ["https://example.com/a"])
    }

    @Test func aClickOnAFileOfTheProjectOpensItsTab() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let browser = try Browser()
        defer { browser.tearDown() }
        let (controller, view) = await shown(fixture, ["src/cart.ts:12:3", "../a.ts", "src/gone.ts", "/etc/hosts"])
        let terminal = try #require(view)
        click(terminal, x: 20, row: 2)
        click(terminal, x: 20, row: 3)
        await pump(0.2)
        #expect(browser.opened.isEmpty && controller.window?.attachedSheet == nil)
        click(terminal, x: 20)
        #expect(await waitUntil { controller.model.selection?.path == "src/cart.ts" && controller.model.lineRequest?.line == 12 })
        // From where the shell is now.
        click(terminal, x: 20, row: 1)
        #expect(await waitUntil { controller.model.selection?.path == "a.ts" })
        #expect(browser.opened.isEmpty && controller.fileTabs.tabs.map(\.path).suffix(2) == ["src/cart.ts", "a.ts"])
    }

    @Test func aProgramThatUsesTheMouseKeepsItsClicks() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let browser = try Browser()
        defer { browser.tearDown() }
        let (_, view) = await shown(fixture, ["https://example.com/a"], mode: #"\033[?1002h\033[?1006h"#)
        let terminal = try #require(view)
        click(terminal, x: 20)
        #expect(browser.opened.isEmpty)
        click(terminal, x: 20, .command)
        #expect(browser.opened.count == 1)
    }
}

/// Stands in for the browser.
private final class Browser {
    private(set) var opened: [URL] = []
    private let method: Method
    private var original: IMP?

    init() throws {
        method = try #require(class_getInstanceMethod(NSWorkspace.self, NSSelectorFromString("openURL:")))
        let record: @convention(block) (AnyObject, NSURL) -> Bool = { [weak self] _, url in
            MainActor.assumeIsolated { self?.opened.append(url as URL) }
            return true
        }
        original = method_setImplementation(method, imp_implementationWithBlock(record))
    }

    func tearDown() {
        if let original { method_setImplementation(method, original) }
    }
}
