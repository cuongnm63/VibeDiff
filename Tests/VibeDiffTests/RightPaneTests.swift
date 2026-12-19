import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@MainActor
final class LaunchCounter {
    var count = 0

    var launcher: ChatSession.Launcher {
        { [self] _ in
            count += 1
            return .failure(.notFound)
        }
    }
}

@Suite(.serialized) @MainActor
struct RightPaneTests {
    @Test func aWindowStartsWithOneChatAndNoTerminal() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        #expect(controller.rightPane.chats.count == 1 && !controller.codeArea.isPanelShown)
        #expect(await waitUntil { launches.count == 1 })
        await pump(0.5)
        #expect(!shellStarted(controller) && controller.strip.terminalButton.state == .off)
    }

    @Test func aChatBehindAHiddenPaneWaitsUntilThePaneOpens() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        WindowLayoutStore(storage: fixture.storage).sideCollapsed = true
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        await pump(0.5)
        #expect(launches.count == 0)
        controller.toggleSidePane(nil)
        #expect(await waitUntil { launches.count == 1 })
    }

    @Test func aNewChatBehindAHiddenPaneStartsOne() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        WindowLayoutStore(storage: fixture.storage).sideCollapsed = true
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        controller.newChat(nil)
        #expect(await waitUntil { launches.count == 1 })
        #expect(controller.rightPane.chats.count == 1 && controller.chat.hasFocus)
        controller.toggleSidePane(nil)
        controller.newChat(nil)
        #expect(controller.rightPane.chats.count == 2 && !controller.split.sideItem.isCollapsed)
        #expect(await waitUntil { launches.count == 2 })
        await pump(0.3)
        #expect(launches.count == 2)
    }

    @Test func commandJHidesThePane() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        #expect(controller.chat.hasFocus)
        keyboard.press("j", code: 38, .command)
        #expect(await waitUntil { controller.split.sideItem.isCollapsed })
        #expect(controller.window?.firstResponder === controller.code.codeView)
        keyboard.press("j", code: 38, .command)
        #expect(await waitUntil { !controller.split.sideItem.isCollapsed })
        #expect(controller.chat.hasFocus)
    }

    @Test func everyTabHasAConversationOfItsOwn() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        let pane = controller.rightPane, bar = pane.bar
        let keyboard = Keyboard(controller)
        #expect(await waitUntil { launches.count == 1 })
        let first = controller.chat
        _ = first.session.transcript
        keyboard.press("t", code: 17, .command)
        #expect(pane.chats.count == 2 && controller.chat !== first && controller.chat.hasFocus)
        #expect(await waitUntil { launches.count == 2 })
        #expect(first.view.isHidden && !controller.chat.view.isHidden && first.session !== controller.chat.session)
        #expect(bar.tabs.map(\.item.title) == ["New Chat", "New Chat"])

        // Back and forth starts nothing again.
        bar.tabs[0].onChoose()
        #expect(controller.chat === first && first.hasFocus)
        keyboard.press("}", code: 30, [.command, .shift])
        #expect(controller.chat === pane.chats[1])
        await pump(0.3)
        #expect(launches.count == 2)

        click(bar.addButton)
        #expect(pane.chats.count == 3)
        click(bar.tabs[2].closeButton)
        #expect(pane.chats.count == 2 && controller.chat === pane.chats[1] && controller.chat.hasFocus)
        click(bar.tabs[0].closeButton)
        click(bar.tabs[0].closeButton)
        // The last one makes room for a new chat.
        #expect(pane.chats.count == 1 && bar.tabs.count == 1 && controller.chat.session.state != .ended)
        #expect(await waitUntil { launches.count == 4 })
    }

    @Test func plusAndTheShownTabStayInSight() async throws {
        let bar = TabBar(addTitle: "New", label: "Tabs")
        let owners = (0..<12).map { _ in NSObject() }
        let items = owners.enumerated().map { TabBar.Item(id: ObjectIdentifier($1), title: "A longer title \($0)") }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: TabBar.height))
        bar.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(bar)
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: host.leadingAnchor), bar.topAnchor.constraint(equalTo: host.topAnchor),
                                     bar.trailingAnchor.constraint(equalTo: host.trailingAnchor)])
        func isInSight(_ view: NSView) -> Bool { view.visibleRect.width >= view.bounds.width - 1 && view.bounds.width > 0 }
        // A long title leaves room for the dot and the button.
        bar.show([.init(id: items[0].id, title: String(repeating: "long title ", count: 9), status: .waiting)], shown: nil)
        host.layoutSubtreeIfNeeded()
        let long = bar.tabs[0], dot = long.dot.convert(long.dot.bounds, to: long), close = long.closeButton.convert(long.closeButton.bounds, to: long)
        #expect(!long.dot.isHidden && dot.width >= 5 && dot.minX >= 0 && close.width >= 8 && close.maxX <= long.bounds.maxX && long.bounds.width == 170)
        // With room, "+" is right behind the last tab.
        bar.show(Array(items.prefix(1)), shown: items[0].id)
        host.layoutSubtreeIfNeeded()
        let end = bar.tabs[0].convert(bar.tabs[0].bounds, to: bar).maxX
        #expect(abs(bar.addButton.frame.minX - end) < 4)
        bar.show(items, shown: items[11].id)
        host.layoutSubtreeIfNeeded()
        #expect(isInSight(bar.tabs[11]) && isInSight(bar.addButton))
        host.setFrameSize(NSSize(width: 300, height: TabBar.height))
        host.layoutSubtreeIfNeeded()
        #expect(isInSight(bar.tabs[11]) && isInSight(bar.addButton))
    }

    @Test func closedChatsAreReleased() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        weak var closed: ChatViewController?
        do {
            closed = controller.rightPane.newChat()
            await pump(0.2)
            click(controller.rightPane.bar.tabs[1].closeButton)
        }
        #expect(await waitUntil { closed == nil })
    }
}

@Suite(.serialized) @MainActor
struct BottomPanelTests {
    @Test func theIconShowsAndHidesTheTerminal() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let button = controller.strip.terminalButton
        click(button)
        #expect(controller.codeArea.isPanelShown && button.state == .on)
        #expect(await waitUntil { shellStarted(controller) && controller.terminal.foreground() != nil })
        #expect(controller.terminal.hasFocus)
        // The first output has arrived once the prompt is drawn; a command would be scheduled by then.
        await pump(1)
        #expect(!controller.terminal.startupCommandScheduled && !controller.terminal.hasRunningCommand)
        let shell = controller.terminal.foreground()?.shell
        click(button)
        #expect(!controller.codeArea.isPanelShown && button.state == .off && !controller.terminal.hasFocus)
        click(button)
        #expect(controller.terminal.foreground()?.shell == shell && controller.panel.tabs.count == 1)
        // The next window opens with one too.
        #expect(fixture.open(command: nil).codeArea.isPanelShown)
    }

    @Test func plusOpensMoreTerminalsAndClosingEndsThem() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: "sleep 1000")
        let bar = controller.panel.bar
        #expect(await waitUntil { controller.hasRunningCommand })
        let first = controller.terminal
        let job = try #require(first.foreground())
        click(bar.addButton)
        #expect(bar.tabs.map(\.item.title) == ["Terminal", "Terminal 2"] && controller.terminal !== first)
        #expect(await waitUntil { shellStarted(controller) && controller.terminal.hasFocus })
        // The command of the window belongs to the first one only.
        await pump(1)
        #expect(!controller.terminal.startupCommandScheduled && controller.hasRunningCommand)

        click(bar.tabs[0].closeButton)
        let sheet = try #require(controller.window?.attachedSheet)
        #expect(controller.panel.tabs.count == 2)
        controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { controller.panel.tabs.count == 1 })
        #expect(await waitUntil { liveProcesses(group: job.group, pid: job.shell) == 0 })
        #expect(controller.codeArea.isPanelShown)

        let last = try #require(controller.terminal.foreground())
        click(bar.tabs[0].closeButton)
        #expect(!controller.codeArea.isPanelShown && controller.panel.tabs.isEmpty)
        #expect(await waitUntil { liveProcesses(group: last.group, pid: last.shell) == 0 })
        click(controller.strip.terminalButton)
        #expect(await waitUntil { shellStarted(controller) && controller.panel.tabs.count == 1 })
    }

    @Test func closingTheWindowEndsEveryTerminal() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        var shells: [pid_t] = []
        for _ in 0..<3 {
            controller.newTerminal(nil)
            #expect(await waitUntil { controller.terminal.foreground() != nil })
            shells.append(try #require(controller.terminal.foreground()?.shell))
        }
        #expect(Set(shells).count == 3)
        controller.window?.close()
        #expect(await waitUntil { shells.allSatisfy { liveProcesses(pid: $0) == 0 } })
    }
}
