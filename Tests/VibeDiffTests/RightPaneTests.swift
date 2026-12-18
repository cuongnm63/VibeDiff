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
    @Test func chatIsTheDefault() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        #expect(controller.rightPane.content == .chat)
        #expect(await waitUntil { launches.count == 1 })
        await pump(0.5)
        #expect(controller.terminal.foreground() == nil)
        #expect(!shellStarted(controller))
    }

    @Test func terminalStartsAsAPlainShellOnFirstShow() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        controller.rightPane.show(.terminal)
        #expect(await waitUntil { shellStarted(controller) && controller.terminal.foreground() != nil })
        // The first output has arrived once the prompt is drawn; a command would be scheduled by then.
        await pump(1.0)
        #expect(!controller.terminal.startupCommandScheduled)
        #expect(!controller.terminal.hasRunningCommand)
    }

    @Test func choiceIsRemembered() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let first = fixture.open(command: nil)
        first.rightPane.show(.terminal)
        #expect(fixture.storage.read("VibeDiff.rightPane") as? String == "terminal")
        let second = fixture.open(command: nil)
        #expect(second.rightPane.content == .terminal)
        second.rightPane.show(.chat)
        #expect(fixture.storage.read("VibeDiff.rightPane") as? String == "chat")
    }

    @Test func chatStartsOnlyWhenShown() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        WindowLayoutStore(storage: fixture.storage).rightPane = .terminal
        let launches = LaunchCounter()
        let controller = fixture.open(command: nil, chat: launches.launcher)
        await pump(0.5)
        #expect(launches.count == 0)
        controller.rightPane.show(.chat)
        #expect(await waitUntil { launches.count == 1 })
        controller.rightPane.show(.terminal)
        controller.rightPane.show(.chat)
        await pump(0.3)
        #expect(launches.count == 1)
    }

    @Test func chatBehindAHiddenPaneWaitsUntilThePaneOpens() async {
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

    @Test func commandJHidesThePaneAndShiftCommandJSwitches() async {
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

        keyboard.press("J", code: 38, [.command, .shift])
        #expect(controller.rightPane.content == .terminal)
        #expect(controller.terminal.hasFocus && controller.rightPane.hasFocus)
        keyboard.press("J", code: 38, [.command, .shift])
        #expect(controller.rightPane.content == .chat)
        #expect(controller.chat.hasFocus && !controller.terminal.hasFocus)
    }

    @Test func commandThreeFocusesTheShownSide() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        keyboard.show(2)
        #expect(!controller.rightPane.hasFocus)
        keyboard.show(3)
        #expect(controller.chat.hasFocus)

        controller.rightPane.show(.terminal)
        keyboard.show(2)
        controller.split.sideItem.isCollapsed = true
        keyboard.show(3)
        #expect(!controller.split.sideItem.isCollapsed)
        #expect(controller.terminal.hasFocus)
    }

    @Test func segmentedControlSwitches() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let control = controller.rightPane.control
        #expect(control.labels == ["Chat", "Terminal"] && control.selectedSegment == 0)
        control.selectedSegment = 1
        control.sendAction(control.action, to: control.target)
        #expect(controller.rightPane.content == .terminal && controller.terminal.hasFocus)
        controller.rightPane.show(.chat)
        #expect(control.selectedSegment == 0)
    }
}

extension NSSegmentedControl {
    var labels: [String] { (0..<segmentCount).compactMap { label(forSegment: $0) } }
}
