import AppKit
import Foundation
import SwiftTerm
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct ChatProblemTests {
    @Test func notFoundMessage() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        let problem = controller.chat.problemView
        #expect(await waitUntil { problem.isShown })
        #expect(problem.message.stringValue == "Claude Code was not found. Install it, or check that your shell's PATH includes it.")
        #expect(problem.buttons.map(\.title) == ["Show Terminal", "Try Again"])

        click(problem.buttons[0])
        #expect(controller.codeArea.isPanelShown && controller.panel.isTerminalShown)
        #expect(await waitUntil { controller.terminal.hasFocus })

        click(problem.buttons[1])
        #expect(await waitUntil { launches.count == 2 })
    }

    @Test func notLoggedInMessage() async throws {
        let probe = try ChatProbe("20_error_not_logged_in")
        defer { probe.tearDown() }
        probe.send("Reply with the word ok")
        let problem = probe.chat.problemView
        #expect(await waitUntil { problem.isShown })
        #expect(problem.message.stringValue.contains("Log in, then send your message again"))
        #expect(problem.buttons.map(\.title) == ["Log In", "Show Terminal"])

        click(problem.buttons[1])
        let controller = probe.controller!
        #expect(controller.codeArea.isPanelShown && controller.panel.isTerminalShown)
        #expect(await waitUntil { shellStarted(controller) && controller.terminal.hasFocus })
        await pump(1)
        let terminalView = try #require(controller.terminal.terminalView)
        terminalView.selectAll()
        let shown = terminalView.getSelection() ?? ""
        #expect(!shown.contains("auth login"))
        #expect(!controller.terminal.startupCommandScheduled)

        // The next message restarts Claude Code, so it reads the login again.
        probe.chat.focus()
        probe.send("again")
        #expect(await waitUntil { !problem.isShown })
        #expect(await waitUntil { probe.chat.session.state == .running && probe.userMessages.last == "again" })
        let arguments = try probe.fake.arguments(in: probe.fakeFolder.url)
        #expect(Array(arguments.suffix(2)) == ["--resume", "5e244898-c12a-4199-bc18-649aa330ca3f"])
    }

    @Test func stoppedMessageRestarts() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let plain = try Fixture("01_plain_text")
        let turn = [4, 5, 6].map { String(decoding: plain.lines[$0 - 1].data ?? Data(), as: UTF8.self) }
        let folder = try TemporaryFolder()
        let claude = try FakeClaude(steps: [.init(output: turn, errors: ["boom", "it broke"], exitCode: 1)]).install(in: folder.url)
        let launches = LaunchCounter()
        let root = fixture.folder
        let controller = fixture.open(command: nil, chat: { session in
            launches.count += 1
            return ClaudeLaunch.prepare(folder: root, session: session, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path)
        })
        let keyboard = Keyboard(controller)
        keyboard.type("Reply with the word ok")
        keyboard.enter()
        let problem = controller.chat.problemView
        #expect(await waitUntil { problem.isShown })
        #expect(problem.message.stringValue == "Claude Code stopped (exit code 1).")
        #expect(problem.details.stringValue == "boom\nit broke")
        #expect(problem.details.isHidden)
        click(problem.detailsButton)
        #expect(!problem.details.isHidden)
        #expect(problem.buttons.map(\.title) == ["Restart"])

        // Until it is restarted, a message stays in the field.
        controller.chat.focus()
        keyboard.type("later")
        keyboard.enter()
        #expect(controller.chat.input.textView.string == "later")

        click(problem.buttons[0])
        #expect(await waitUntil { launches.count == 2 })
        #expect(!problem.isShown)
    }

    @Test func aSignalAndAFailedStartAreExplained() {
        let view = ChatProblemView()
        view.show(.stopped(exitCode: nil, errorOutput: ""))
        #expect(view.message.stringValue == "Claude Code was stopped by a signal.")
        #expect(view.detailsButton.isHidden)
        view.show(.failedToStart("Permission denied."))
        #expect(view.message.stringValue == "Claude Code could not start: Permission denied.")
        #expect(view.buttons.map(\.title) == ["Show Terminal", "Try Again"])
    }

    @Test func apiErrorOffersTryAgain() async throws {
        let probe = try ChatProbe("19_error_api_500_retries")
        defer { probe.tearDown() }
        probe.send("[[E500]] Reply with the word ok")
        #expect(await waitUntil { probe.text.contains("API Error: 500") && probe.text.contains("Try Again") })
        let error = try #require(probe.chat.session.transcript.items.last { if case .error(.api, _) = $0.content { true } else { false } })
        probe.chat.textView.clicked(onLink: ChatLink.url(.tryAgain(itemID: error.id)), at: 0)
        #expect(await waitUntil { probe.userMessages == ["[[E500]] Reply with the word ok", "[[E500]] Reply with the word ok"] })
    }

    @Test func unreadableOutputIsOneLineThatExpands() {
        let renderer = ChatRenderer(root: URL(fileURLWithPath: "/tmp/project", isDirectory: true))
        let content = ChatItemContent.note(.unreadable, "garbage one\ngarbage two")
        let collapsed = renderer.render(ChatItem(id: 4, content: content, isExpanded: false)).string
        #expect(collapsed.hasPrefix("Claude Code printed output the app could not read"))
        #expect(!collapsed.contains("garbage"))
        let expanded = renderer.render(ChatItem(id: 4, content: content, isExpanded: true)).string
        #expect(expanded.contains("garbage one\ngarbage two"))
        #expect(ChatLink(ChatLink.url(.tryAgain(itemID: 7))) == .tryAgain(itemID: 7))
    }
}
