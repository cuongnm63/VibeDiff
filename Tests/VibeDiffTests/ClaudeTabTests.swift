import AppKit
import Foundation
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// A project window whose chats run a stand-in for Claude Code's terminal window.
@MainActor
final class ClaudeProbe {
    let fixture = WindowFixture()
    let fakeFolder: TemporaryFolder
    private(set) var controller: ProjectWindowController!
    private(set) var keyboard: Keyboard!

    init(_ fake: FakeClaude = FakeClaude(), monitor: AccountMonitor = AccountMonitor(), hidesPane: Bool = false, changing changes: [String: [Int]] = [:]) throws {
        if !changes.isEmpty { fixture.makeRepo(lines: 40, changing: changes) }
        if hidesPane { WindowLayoutStore(storage: fixture.storage).sideCollapsed = true }
        fakeFolder = try TemporaryFolder()
        let claude = try fake.install(in: fakeFolder.url)
        let root = fixture.folder
        controller = fixture.open(command: nil, chat: { session in
            ClaudeLaunch.prepare(folder: root, session: session, environment: ["PATH": "/usr/bin:/bin", "HOME": root.path], claudePath: claude.path)
        }, monitor: monitor)
        keyboard = Keyboard(controller)
    }

    func tearDown() { fixture.tearDown() }

    var chat: ClaudeTab { controller.chat }
    var arguments: [String]? { FakeClaude.arguments(in: fakeFolder.url) }
    var configFolder: String? { FakeClaude.configFolder(in: fakeFolder.url) }
    var input: String { FakeClaude.input(in: fakeFolder.url) }

    /// Opens the pane, which starts the shown chat, and waits until Claude Code has drawn.
    func started() async -> Bool {
        controller.showSidePane(nil)
        return await waitUntil { self.arguments != nil && self.chat.isRunning && !self.chat.conversationTitle.isEmpty }
    }
}

@Suite(.serialized) @MainActor
struct ClaudeTabTests {
    @Test func aChatIsClaudeCodeInItsTerminal() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(probe.arguments == nil)
        #expect(await probe.started())
        #expect(probe.arguments == [] && probe.configFolder == "")
        #expect(probe.chat.conversationTitle == "Fix the coupon" && probe.controller.rightPane.bar.tabs.first?.item.title == "Fix the coupon")
        #expect(probe.chat.hasFocus)
    }

    @Test func continueLastConversationContinuesIt() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(await probe.started())
        #expect(probe.arguments == [])
        // A running one stays what it is: this goes into a new tab.
        probe.controller.continueLastConversation(nil)
        #expect(await waitUntil { probe.arguments == ["--continue"] })
        #expect(probe.controller.rightPane.chats.count == 2)
    }

    @Test func aChatThatHasNotStartedContinuesTheLastConversation() async throws {
        let probe = try ClaudeProbe(hidesPane: true)
        defer { probe.tearDown() }
        await pump(0.5)
        #expect(probe.arguments == nil)
        probe.controller.continueLastConversation(nil)
        #expect(await waitUntil { probe.arguments == ["--continue"] })
        #expect(probe.controller.rightPane.chats.count == 1)
    }

    @Test func codeAndFilesArePutInItsInput() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(await probe.started())
        probe.controller.addToClaude("src/my cart.ts")
        probe.chat.paste(ClaudeMention.selection(path: "a.ts", lines: 3...5, version: nil, text: "x"))
        probe.chat.paste(ClaudeMention.selection(path: "a.ts", lines: 2...2, version: "commit abc1234", text: "let a = 1"))
        #expect(await waitUntil { probe.input.hasSuffix("\u{1B}[201~") })
        #expect(probe.input == "@\"src/my cart.ts\" @a.ts#L3-5 \u{1B}[200~line 2 of a.ts, in commit abc1234:\n```\nlet a = 1\n```\n\u{1B}[201~")
    }

    @Test func theSelectionIsSentElseTheFile() async throws {
        let probe = try ClaudeProbe(changing: ["a.ts": [30]])
        defer { probe.tearDown() }
        #expect(await probe.started())
        #expect(await waitUntil { probe.controller.code.codeView.isEditable && !probe.controller.code.isPreparing })
        let view = probe.controller.code.codeView
        probe.controller.code.mode = .full
        probe.controller.window?.makeFirstResponder(view)
        view.setSelection(from: TextPosition(row: 1, utf16Offset: 0), to: TextPosition(row: 3, utf16Offset: 2))
        probe.controller.addFileToClaude(nil)
        #expect(await waitUntil { probe.input == "@a.ts#L2-4 " })
        view.putCaret(on: .init(side: .new, line: 2), utf16Offset: 0)
        probe.controller.addFileToClaude(nil)
        #expect(await waitUntil { probe.input == "@a.ts#L2-4 @a.ts " })
    }

    @Test func whatComesBeforeItIsReadyWaits() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.chat.paste("@a.ts ")
        #expect(await probe.started())
        #expect(await waitUntil { probe.input == "@a.ts " })
    }

    @Test func anEndedChatStartsAgainWithItsConversation() async throws {
        let probe = try ClaudeProbe(FakeClaude(exitCode: 3))
        defer { probe.tearDown() }
        probe.controller.showSidePane(nil)
        #expect(await waitUntil { probe.chat.problem == "Claude Code ended with code 3." })
        #expect(probe.controller.rightPane.bar.tabs.first?.item.status == .failed)
        let again = try #require(find(NSButton.self, in: probe.chat.view) { $0.title == "Start Again" })
        click(again)
        #expect(await waitUntil { probe.arguments == ["--continue"] })
    }

    @Test func withoutClaudeCodeTheTabSaysSo() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        controller.showSidePane(nil)
        #expect(await waitUntil { controller.chat.problem?.hasPrefix("Claude Code was not found.") == true })
    }

    @Test func closingAChatHangsUpItsClaudeCode() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(await probe.started())
        let pid = try #require(probe.chat.terminalView?.process?.shellPid)
        let teardowns = probe.controller.rightPane.shutdown()
        #expect(teardowns.map(\.shell) == [pid])
        ProcessTeardown.finishLater(teardowns)
        #expect(await waitUntil { kill(pid, 0) != 0 })
    }
}

/// The first view of that type below `view` that `matches`.
@MainActor
func find<View: NSView>(_ type: View.Type, in view: NSView, _ matches: (View) -> Bool = { _ in true }) -> View? {
    if let found = view as? View, matches(found) { return found }
    for child in view.subviews { if let found = find(type, in: child, matches) { return found } }
    return nil
}
