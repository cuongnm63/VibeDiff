import AppKit
import Foundation
import os
import SwiftTerm
import Testing
import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// A chat whose `claude` is the given script, run in `folder`.
private func chat(_ claude: URL, in folder: URL) -> ChatSession.Launcher {
    { session in ClaudeLaunch.prepare(folder: folder, session: session, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path) }
}

/// Ignores hangup and termination, and never reads its input.
private let stubbornClaude = "#!/bin/sh\ntrap '' HUP TERM\nwhile :; do sleep 0.1; done\n"

/// When a process vanished, seen from a thread of its own, so a busy main thread cannot make it look late.
private final class DeathWatch: Sendable {
    private let died = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    init(_ pid: pid_t) {
        Thread.detachNewThread { [died] in
            let deadline = ContinuousClock.now + .seconds(15)
            while ContinuousClock.now < deadline {
                if kill(pid, 0) == -1, errno == ESRCH {
                    died.withLock { $0 = .now }
                    return
                }
                usleep(5_000)
            }
        }
    }

    var diedAt: ContinuousClock.Instant? { died.withLock { $0 } }
}

private func texts(in view: NSView?) -> [String] {
    guard let view else { return [] }
    return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
}

@Suite(.serialized)
struct ProjectWindowTests {
    @Test func noRunningCommandAtThePrompt() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "touch \(fixture.marker.path)")
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) })
        #expect(await waitUntil { !controller.hasRunningCommand })
    }

    @Test func runningCommandIsDetected() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "sleep 1000")
        #expect(await waitUntil { controller.hasRunningCommand })
    }

    @Test func closingEndsShellAndCommandThatIgnoresHangUp() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "sh -c 'trap \"\" HUP; sleep 1000'")
        #expect(await waitUntil { controller.hasRunningCommand })
        let foreground = try #require(controller.terminal.foreground())
        #expect(foreground.group != foreground.shell)
        #expect(liveProcesses(group: foreground.group, pid: foreground.shell) > 0)

        controller.window?.close()
        #expect(await waitUntil { liveProcesses(group: foreground.group, pid: foreground.shell) == 0 })
    }

    @Test func quitRightAfterClosingLeavesNothingBehind() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "sh -c 'trap \"\" HUP; sleep 1000'")
        #expect(await waitUntil { controller.hasRunningCommand })
        let foreground = try #require(controller.terminal.foreground())

        // What the app does when the last window closes: no main queue turn runs before termination.
        controller.window?.close()
        ProcessTeardown.finishAll(including: [])
        // Quitting does not wait for SIGKILL to land.
        #expect(await waitUntil(1) { liveProcesses(group: foreground.group, pid: foreground.shell) == 0 })
    }

    @Test func quitWaitsBrieflyAndLeavesNothingBehind() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "sh -c 'trap \"\" HUP; sleep 1000'")
        #expect(await waitUntil { controller.hasRunningCommand })
        let foreground = try #require(controller.terminal.foreground())

        let start = ContinuousClock.now
        ProcessTeardown.finish([try #require(controller.shutdown())])
        #expect(ContinuousClock.now - start < .seconds(1.2))
        #expect(await waitUntil { liveProcesses(group: foreground.group, pid: foreground.shell) == 0 })
    }

    @Test func closedWindowIsReleased() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        weak var weakController: ProjectWindowController?
        weak var weakTerminal: TerminalViewController?
        do {
            let controller = fixture.open(command: nil)
            weakController = controller
            weakTerminal = controller.terminal
            #expect(await waitUntil { shellStarted(controller) })
            controller.window?.close()
            fixture.forget(controller)
        }
        #expect(await waitUntil { weakController == nil && weakTerminal == nil })
    }

    @Test func startupCommandIsSentAfterTheFirstOutput() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.open(command: "touch \(fixture.marker.path)")
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) })
    }

    @Test func closingDuringTheDelayNeverSendsTheStartupCommand() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "touch \(fixture.marker.path)")
        #expect(await waitUntil { controller.terminal.startupCommandScheduled })
        controller.window?.close()
        await pump(1.2)
        #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
    }

    @Test func shellExitShowsReopenBarAndReopenStartsANewShell() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { shellStarted(controller) })
        let first = try #require(controller.terminal.terminalView?.process.shellPid)
        kill(first, SIGHUP)
        #expect(await waitUntil { controller.terminal.isReopenBarVisible })

        controller.terminal.reopenTerminal()
        #expect(await waitUntil {
            let pid = controller.terminal.terminalView?.process.shellPid ?? 0
            return pid > 1 && pid != first && !controller.terminal.isReopenBarVisible
        })
    }

    @Test func togglesCollapseAndRestorePanes() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let split = controller.split
        #expect(!split.changesItem.isCollapsed && !split.sideItem.isCollapsed)

        controller.toggleChanges(nil)
        #expect(await waitUntil { split.changesItem.isCollapsed })
        controller.toggleChanges(nil)
        #expect(await waitUntil { !split.changesItem.isCollapsed })

        controller.toggleSidePane(nil)
        #expect(await waitUntil { split.sideItem.isCollapsed })
        controller.toggleSidePane(nil)
        #expect(await waitUntil { !split.sideItem.isCollapsed })
    }

    @Test func secondCloseRequestAddsNoSecondSheet() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "sleep 1000")
        #expect(await waitUntil { controller.hasRunningCommand })
        let window = controller.window!

        window.performClose(nil)
        #expect(await waitUntil { window.sheets.count == 1 })
        window.performClose(nil)
        await pump(0.3)
        #expect(window.sheets.count == 1)
    }

    @Test func everyWindowSavesItsFrameAndNewWindowsReuseIt() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let first = fixture.open(command: nil)
        let second = fixture.open(command: nil)
        second.window?.setFrame(NSRect(x: 100, y: 100, width: 1100, height: 700), display: false)
        let third = fixture.open(command: nil)
        #expect(third.window?.frame.size == NSSize(width: 1100, height: 700))
        first.window?.setFrame(NSRect(x: 120, y: 120, width: 1000, height: 650), display: false)
        let fourth = fixture.open(command: nil)
        #expect(fourth.window?.frame.size == NSSize(width: 1000, height: 650))
    }

    @Test func paneCollapseIsRemembered() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let first = fixture.open(command: nil)
        first.toggleChanges(nil)
        #expect(await waitUntil { first.split.changesItem.isCollapsed })
        let second = fixture.open(command: nil)
        #expect(second.split.changesItem.isCollapsed)
        #expect(!second.split.sideItem.isCollapsed)
    }

    @Test func aTerminalHiddenAtLaunchRunsButNeverGetsTheKeyboard() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.txt": [10, 40]])
        WindowLayoutStore(storage: fixture.storage).sideCollapsed = true
        let controller = fixture.open(command: "touch marker; cat > typed")
        #expect(controller.split.sideItem.isCollapsed)
        #expect(controller.window?.firstResponder === controller.code.codeView)
        #expect(!controller.terminal.hasFocus)
        controller.terminal.focus()
        #expect(controller.window?.firstResponder === controller.code.codeView)

        // Showing it later must be instant, so its command has run by then.
        #expect(await waitUntil { FileManager.default.fileExists(atPath: fixture.marker.path) })
        #expect(await waitUntil { controller.code.isShowingCode && !controller.code.isPreparing })
        let keyboard = Keyboard(controller)
        keyboard.press("x", code: 7, [])
        keyboard.enter()
        keyboard.optionDown()
        #expect(controller.code.codeView.markedChange != nil)
        await pump(0.5)
        #expect((try? String(contentsOf: fixture.folder.appendingPathComponent("typed"), encoding: .utf8)) == "")

        controller.toggleSidePane(nil)
        #expect(await waitUntil { controller.terminal.hasFocus })
    }

    @Test func hidingTheTerminalTakesTheKeyboardAwayFromIt() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let controller = fixture.open(command: nil)
        #expect(controller.terminal.hasFocus)
        controller.toggleSidePane(nil)
        // At once, not after the animation, which never ends while the display sleeps.
        #expect(controller.window?.firstResponder === controller.code.codeView)
        controller.toggleSidePane(nil)
        #expect(controller.terminal.hasFocus)

        controller.showCode(nil)
        controller.split.sideItem.isCollapsed = true
        controller.showSidePane(nil)
        #expect(controller.terminal.hasFocus)
    }

    @Test func theShellWaitsForTheFinalSizeOfThePane() async {
        let terminal = TerminalViewController(folder: FileManager.default.temporaryDirectory, startupCommand: nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0.01
        defer { window.close() }
        window.contentViewController = terminal
        window.setContentSize(NSSize(width: 500, height: 300))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        await pump(0.3)
        #expect((terminal.terminalView?.process.shellPid ?? 0) == 0)
        terminal.startShell()
        #expect(await waitUntil { (terminal.terminalView?.process.shellPid ?? 0) > 1 })
        if let teardown = terminal.shutdown() { ProcessTeardown.finish([teardown]) }
    }

    @Test func closingAsksWhileClaudeWorks() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let folder = try TemporaryFolder()
        let claude = try folder.executable("claude", "#!/bin/sh\ncat > /dev/null\n")
        let controller = fixture.open(command: nil, chat: chat(claude, in: fixture.folder))
        let window = try #require(controller.window)
        #expect(await waitUntil { controller.chat.session.state == .running })
        #expect(!controller.isChatBusy && !controller.hasRunningCommand)

        controller.chat.session.send("hi")
        #expect(controller.isChatBusy && controller.hasRunningCommand)
        #expect(!controller.windowShouldClose(window))
        #expect(await waitUntil { window.attachedSheet != nil })
        let shown = texts(in: window.attachedSheet?.contentView)
        #expect(shown.contains("Claude is still working. Closing the window stops it."))
    }

    @Test func anOpenCardCountsAsWork() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        probe.send("[[WRITE]] Create a file a.txt containing hi")
        #expect(await waitUntil { probe.chat.session.hasOpenCard })
        #expect(probe.controller.isChatBusy && probe.controller.hasRunningCommand)
    }

    @Test func closingMidTurnLeavesNoProcess() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let folder = try TemporaryFolder()
        let claude = try folder.executable("claude", stubbornClaude)
        let controller = fixture.open(command: nil, chat: chat(claude, in: fixture.folder))
        #expect(await waitUntil { controller.chat.session.state == .running })
        controller.chat.session.send("hi")
        let pid = try #require(controller.chat.session.processID)

        let watch = DeathWatch(pid)
        let closed = ContinuousClock.now
        controller.window?.close()
        #expect(await waitUntil(5) { watch.diedAt != nil })
        let died = try #require(watch.diedAt)
        // It ignores SIGTERM, so it dies of SIGKILL: after the 2 s of patience, within 3 s of the close.
        #expect(died - closed >= .seconds(2))
        #expect(died - closed < .seconds(3))
        #expect(await waitUntil(1) { liveProcesses(group: pid) == 0 })
    }

    @Test func aBusyMainThreadDoesNotDelayTheEnd() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let folder = try TemporaryFolder()
        let claude = try folder.executable("claude", stubbornClaude)
        let controller = fixture.open(command: nil, chat: chat(claude, in: fixture.folder))
        #expect(await waitUntil { controller.chat.session.state == .running })
        controller.chat.session.send("hi")
        let pid = try #require(controller.chat.session.processID)

        let watch = DeathWatch(pid)
        let closed = ContinuousClock.now
        controller.window?.close()
        // The app's main thread can be busy for seconds, for example parsing a large answer.
        usleep(3_500_000)
        #expect(await waitUntil(2) { watch.diedAt != nil })
        let died = try #require(watch.diedAt)
        #expect(died - closed < .seconds(3))
    }

    @Test func quittingWaitsAtMostTwoAndAHalfSeconds() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let folder = try TemporaryFolder()
        let claude = try folder.executable("claude", stubbornClaude)
        let controller = fixture.open(command: nil, chat: chat(claude, in: fixture.folder))
        #expect(await waitUntil { controller.chat.session.state == .running })
        controller.chat.session.send("hi")
        let pid = try #require(controller.chat.session.processID)

        let start = ContinuousClock.now
        let teardowns = controller.shutdownChat()
        #expect(teardowns.count == 1)
        ProcessTeardown.finishAll(including: teardowns)
        let waited = ContinuousClock.now - start
        // 2 s of patience, the 0.5 s grace period, one poll and room for a loaded machine: still below waiting twice.
        #expect(waited < .seconds(3))
        #expect(await waitUntil(1) { liveProcesses(group: pid) == 0 })
        #expect(await waitUntil(1) { kill(pid, 0) == -1 && errno == ESRCH })
    }

    @Test func quittingAnIdleChatOnlyWaitsForItsEnd() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let folder = try TemporaryFolder()
        let ready = folder.url.appendingPathComponent("ready")
        let claude = try folder.executable("claude", "#!/bin/sh\n: > \"$(dirname \"$0\")/ready\"\nexec cat > /dev/null\n")
        let controller = fixture.open(command: nil, chat: chat(claude, in: fixture.folder))
        // Idle means started and reading: under load, starting a script alone can take longer than the bound.
        #expect(await waitUntil { FileManager.default.fileExists(atPath: ready.path) })
        let pid = try #require(controller.chat.session.processID)

        let start = ContinuousClock.now
        let teardowns = controller.shutdownChat()
        #expect(teardowns.count == 1)
        // Only this window's teardown: finishAll would also wait for what other suites' closed windows left.
        ProcessTeardown.finish(teardowns)
        // Well under the 2 s of patience, which is what waiting for an idle chat by mistake would take.
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(await waitUntil(1) { liveProcesses(group: pid) == 0 })
    }

    @Test func failureReasonsAreSentences() {
        let errors: [LocalProcessError] = [
            .alreadyRunning, .notRunning, .forkFailed(EAGAIN), .writeChannelFailed(EBADF),
            .writeFailed(code: EPIPE, bytesWritten: 0), .descriptorDuplicationFailed(EMFILE),
        ]
        for error in errors {
            let text = TerminalViewController.reason(error)
            #expect(text.hasSuffix(".") && !text.contains("LocalProcessError"))
        }
    }
}
