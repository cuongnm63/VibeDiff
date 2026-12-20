import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct FileSwitcherTests {
    private func opened(_ fixture: WindowFixture) async -> (ProjectWindowController, Keyboard) {
        fixture.makeRepo(changing: ["a.ts": [3], "b.ts": [3], "src/c.ts": [3]])
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.model.files.count == 3 && controller.code.isShowingCode })
        for path in ["a.ts", "b.ts", "src/c.ts"] {
            controller.openFile(path, line: nil)
            #expect(await waitUntil { controller.fileTabs.shown?.path == path })
        }
        return (controller, Keyboard(controller))
    }

    private func tab(_ keyboard: Keyboard, _ flags: NSEvent.ModifierFlags = .control) { keyboard.press("\t", code: 48, flags) }

    private func send(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags, _ window: NSWindow) {
        window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
    }

    @Test func controlTabGoesBackToTheLastFile() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await opened(fixture)
        let window = try #require(controller.window), switcher = controller.switcher
        func release() { send(.flagsChanged, 59, [], window) }
        tab(keyboard)
        #expect(switcher.isOpen && switcher.rows.map(\.title) == ["c.ts", "b.ts", "a.ts"] && switcher.rows[0].detail == "src" && switcher.selected == "b.ts")
        #expect(controller.fileTabs.shown?.path == "src/c.ts")
        release()
        #expect(!switcher.isOpen && controller.fileTabs.shown?.path == "b.ts")
        // There and back again.
        tab(keyboard)
        #expect(switcher.selected == "src/c.ts")
        tab(keyboard)
        tab(keyboard)
        #expect(switcher.selected == "b.ts")
        tab(keyboard, [.control, .shift])
        send(.keyDown, 126, .control, window)
        #expect(switcher.selected == "src/c.ts")
        send(.keyDown, 125, .control, window)
        release()
        #expect(controller.fileTabs.shown?.path == "a.ts")

        tab(keyboard)
        send(.keyDown, 53, .control, window)
        release()
        #expect(!switcher.isOpen && controller.fileTabs.shown?.path == "a.ts")
        // Backspace closes the file.
        tab(keyboard)
        send(.keyDown, 51, .control, window)
        #expect(switcher.rows.map(\.title) == ["a.ts", "c.ts"] && switcher.selected == "src/c.ts" && controller.fileTabs.tabs.count == 2)
        switcher.onChoose("src/c.ts")
        #expect(!switcher.isOpen && controller.fileTabs.shown?.path == "src/c.ts")
    }
}
