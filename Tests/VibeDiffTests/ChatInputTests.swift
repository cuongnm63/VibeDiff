import AppKit
import Testing
@testable import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct ChatInputTests {
    private func initialized(_ name: String) async throws -> ChatProbe {
        let probe = try ChatProbe(name)
        #expect(await waitUntil { probe.chat.session.hasInitialized })
        return probe
    }

    private func tab(_ probe: ChatProbe) {
        probe.keyboard.press("\t", code: 48, [])
    }

    private func retype(_ probe: ChatProbe, _ text: String) {
        probe.chat.input.clear()
        probe.keyboard.type(text)
    }

    @Test func slashMenuFilters() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        let menu = probe.chat.input.slashMenu
        #expect(menu.isHidden)
        probe.keyboard.type("/con")
        #expect(!menu.isHidden)
        #expect(menu.shown.map(\.name) == ["context", "config"])
        #expect(menu.filter("rev").map(\.name) == ["code-review"])
        #expect(menu.filter("").count == 49)
        retype(probe, "/")
        #expect(menu.shown.count == 49 && !menu.isHidden)
        retype(probe, "/nothing")
        #expect(menu.isHidden)
    }

    @Test func noSlashMenuBeforeInitialize() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        #expect(await waitUntil { controller.chat.hasFocus })
        keyboard.type("/con")
        #expect(controller.chat.input.slashMenu.isHidden)
        #expect(!controller.chat.input.modeMenu.isEnabled && !controller.chat.input.modelMenu.isEnabled)
    }

    @Test func tabCompletes() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        let menu = probe.chat.input.slashMenu
        probe.keyboard.type("/con")
        tab(probe)
        #expect(probe.input == "/context ")
        #expect(menu.isHidden)

        retype(probe, "/con")
        probe.keyboard.arrowDown()
        tab(probe)
        #expect(probe.input == "/config ")

        retype(probe, "/con")
        probe.keyboard.escape()
        #expect(menu.isHidden)
        #expect(probe.input == "/con")

        retype(probe, "/con")
        #expect(!menu.isHidden)
        probe.keyboard.enter()
        #expect(probe.input == "/context ")
        #expect(menu.isHidden)
        await pump(0.3)
        #expect(probe.userMessages.isEmpty)
    }

    @Test func slashOnlyAtTheStart() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        probe.keyboard.type("a /c")
        #expect(probe.chat.input.slashMenu.isHidden)
        retype(probe, "x\n/c")
        #expect(probe.chat.input.slashMenu.isHidden)
    }

    @Test func modeMenu() async throws {
        let probe = try await initialized("14_set_permission_mode_set_model")
        defer { probe.tearDown() }
        let menu = probe.chat.input.modeMenu
        #expect(menu.isEnabled)
        #expect(menu.itemTitles == ["Ask", "Accept Edits", "Plan"])
        #expect(menu.titleOfSelectedItem == "Ask")
        probe.send("Reply with the word ok")
        #expect(await waitUntil { probe.text.contains("ok") && !probe.chat.session.isBusy })

        menu.selectItem(withTitle: "Accept Edits")
        click(menu)
        #expect(await waitUntil { probe.received.last?["request"]?["subtype"]?.stringValue == "set_permission_mode" })
        #expect(probe.received.last?["request"]?["mode"]?.stringValue == "acceptEdits")
        #expect(await waitUntil { probe.chat.session.permissionMode == .acceptEdits })
        #expect(menu.titleOfSelectedItem == "Accept Edits")

        probe.chat.session.receive(.sessionStarted(SessionInfo(sessionID: "s", model: "claude-haiku-5-5",
                                                               permissionMode: PermissionMode(rawValue: "bypassPermissions"), version: "")))
        #expect(menu.itemTitles == ["Ask", "Accept Edits", "Plan", "bypassPermissions"])
        #expect(menu.titleOfSelectedItem == "bypassPermissions")
        #expect(menu.selectedItem?.isEnabled == false)
        #expect(menu.itemArray.prefix(3).allSatisfy { $0.isEnabled })
    }

    @Test func modelMenu() async throws {
        let probe = try await initialized("14_set_permission_mode_set_model")
        defer { probe.tearDown() }
        let menu = probe.chat.input.modelMenu
        #expect(menu.isEnabled)
        #expect(menu.itemTitles == ["Default (recommended)", "Opus", "Fable", "Sonnet", "Haiku"])
        probe.send("Reply with the word ok")
        #expect(await waitUntil { probe.chat.session.model == "claude-haiku-5-5" })
        #expect(menu.titleOfSelectedItem == "Haiku")

        menu.selectItem(withTitle: "Sonnet")
        click(menu)
        #expect(await waitUntil { probe.received.last?["request"]?["subtype"]?.stringValue == "set_model" })
        #expect(probe.received.last?["request"]?["model"]?.stringValue == "sonnet")

        probe.chat.session.receive(probe.recording.message(15))
        #expect(probe.chat.session.model == "claude-sonnet-5-5")
        #expect(menu.titleOfSelectedItem == "Sonnet")
    }
}
