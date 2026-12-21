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
        #expect(menu.shown.map(\.name) == ["context", "config", "resume"])
        #expect(menu.filter("rev").map(\.name) == ["code-review"])
        #expect(menu.filter("").count == 50)
        retype(probe, "/")
        #expect(menu.shown.count == 50 && !menu.isHidden)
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
        #expect(probe.input == "/con", "\(probe.input.debugDescription)")

        retype(probe, "/con")
        #expect(!menu.isHidden)
        probe.keyboard.enter()
        #expect(probe.input == "/context ")
        #expect(menu.isHidden)
        await pump(0.3)
        #expect(probe.userMessages.isEmpty)
    }

    @Test func returnPrefersAnExactMatch() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        func command(_ name: String, _ aliases: [String] = []) -> SlashCommand {
            SlashCommand(name: name, description: "", argumentHint: "", aliases: aliases)
        }
        probe.chat.input.slashMenu.commands = [command("context-extra"), command("context"), command("cost-report"), command("usage", ["cost"])]
        probe.keyboard.type("/context")
        probe.keyboard.enter()
        #expect(probe.input == "/context ")
        retype(probe, "/cost")
        probe.keyboard.enter()
        #expect(probe.input == "/usage ")
        retype(probe, "/con")
        probe.keyboard.enter()
        #expect(probe.input == "/context-extra ")
    }

    @Test func skillsOfOtherAccountsSayWhoHasThem() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        let accounts = probe.controller.accounts, home = accounts.home, work = accounts.add("Work")
        for skill in [".claude/skills/own-task", work.folder.dropFirst(home.count + 1) + "/skills/team-task", work.folder.dropFirst(home.count + 1) + "/skills/no-skill"] as [String] {
            try FileManager.default.createDirectory(atPath: home + "/" + skill, withIntermediateDirectories: true)
            if !skill.hasSuffix("no-skill") { try "x".write(toFile: home + "/" + skill + "/SKILL.md", atomically: true, encoding: .utf8) }
        }
        let menu = probe.chat.input.slashMenu
        // Found by a later part of the name too.
        probe.keyboard.type("/task")
        #expect(menu.shown == [SlashCommand(name: "team-task", account: "Work")])
        probe.keyboard.enter()
        #expect(probe.input == "/task")
        #expect(accounts.skillsElsewhere(than: work) == [SlashCommand(name: "own-task", account: "Default")])
        // One that was added later is in the list of the next turn.
        probe.chat.session.receive(.sessionStarted(SessionInfo(sessionID: "s", model: "m", permissionMode: .ask, version: "", commands: ["context", "new-task"])))
        #expect(probe.chat.session.commands.filter { $0.name == "context" }.count == 1)
        retype(probe, "/new")
        #expect(menu.shown.map(\.name).contains("new-task"))
    }

    @Test func keysGoToTheInputMethodWhileItComposes() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        let field = probe.chat.input.textView
        let menu = probe.chat.input.slashMenu
        probe.keyboard.type("/con")
        field.setMarkedText("t", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(field.hasMarkedText())
        let selected = menu.selected
        probe.keyboard.arrowDown()
        probe.keyboard.press("\t", code: 48, [])
        // Without an input method here, the text view takes the keys itself; the menu takes none of them.
        #expect(menu.selected == selected)
        #expect(!field.string.hasPrefix("/context "))
    }

    @Test func undoAfterCompletionRestoresWhatWasTyped() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        probe.keyboard.type("/con")
        // Undo groups end with the run loop turn, as between two key presses.
        await pump(0.1)
        tab(probe)
        await pump(0.1)
        #expect(probe.input == "/context ")
        probe.chat.input.textView.undoManager?.undo()
        #expect(probe.input == "/con")
    }

    @Test func newCommandsRefilterTheOpenMenu() async throws {
        let probe = try await initialized("01_plain_text")
        defer { probe.tearDown() }
        let menu = probe.chat.input.slashMenu
        probe.keyboard.type("/con")
        #expect(menu.shown.map(\.name) == ["context", "config", "resume"])
        menu.commands = probe.chat.session.commands.filter { $0.name != "context" }
        #expect(menu.shown.map(\.name) == ["config"] && !menu.isHidden)
        menu.commands = []
        #expect(menu.isHidden && menu.shown.isEmpty)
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
        #expect(menu.itemTitles == ["Ask", "Accept Edits", "Plan", "Auto"])
        #expect(menu.titleOfSelectedItem == "Ask")
        probe.send("Reply with the word ok")
        #expect(await waitUntil { probe.text.contains("ok") && !probe.chat.session.isBusy })

        menu.selectItem(withTitle: "Accept Edits")
        click(menu)
        #expect(await waitUntil { probe.received.last?["request"]?["subtype"]?.stringValue == "set_permission_mode" })
        #expect(probe.received.last?["request"]?["mode"]?.stringValue == "acceptEdits")
        #expect(await waitUntil { probe.chat.session.permissionMode == .acceptEdits })
        #expect(menu.titleOfSelectedItem == "Accept Edits")
        menu.selectItem(withTitle: "Auto")
        click(menu)
        #expect(await waitUntil { probe.received.last?["request"]?["mode"]?.stringValue == "auto" })
        #expect(probe.chat.session.wantedMode == .auto)

        probe.chat.session.receive(.sessionStarted(SessionInfo(sessionID: "s", model: "claude-haiku-5-5",
                                                               permissionMode: PermissionMode(rawValue: "bypassPermissions"), version: "")))
        #expect(menu.itemTitles == ["Ask", "Accept Edits", "Plan", "Auto", "bypassPermissions"])
        #expect(menu.titleOfSelectedItem == "bypassPermissions")
        #expect(menu.selectedItem?.isEnabled == false)
        #expect(menu.itemArray.prefix(4).allSatisfy { $0.isEnabled })
    }

    @Test func modelMenu() async throws {
        let probe = try await initialized("14_set_permission_mode_set_model")
        defer { probe.tearDown() }
        let menu = probe.chat.input.modelMenu
        #expect(menu.isEnabled)
        // Claude Code names the model only when a turn starts.
        #expect(menu.itemArray.filter { !$0.isHidden }.map(\.title) == ["Default (recommended)", "Opus", "Fable", "Sonnet", "Haiku"])
        #expect(menu.titleOfSelectedItem == "Model")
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
        #expect(!menu.itemArray.contains { $0.title == "Model" })
    }

    @Test func aModelTypedByHandIsFollowed() async throws {
        let probe = try await initialized("14_set_permission_mode_set_model")
        defer { probe.tearDown() }
        let menu = probe.chat.input.modelMenu
        func started(_ model: String) {
            probe.chat.session.receive(.sessionStarted(SessionInfo(sessionID: "s", model: model, permissionMode: .ask, version: "")))
        }
        probe.send("Reply with the word ok")
        #expect(await waitUntil { probe.text.contains("ok") && !probe.chat.session.isBusy })
        menu.selectItem(withTitle: "Opus")
        click(menu)
        #expect(await waitUntil { probe.received.last?["request"]?["model"]?.stringValue == "opus" })
        // "Default" and "Opus" resolve to the same model: the one chosen here is shown.
        started("claude-opus-5-5")
        #expect(menu.titleOfSelectedItem == "Opus")

        probe.send("/model default")
        #expect(await waitUntil { probe.userMessages.last == "/model default" })
        started("claude-opus-5-5")
        #expect(menu.titleOfSelectedItem == "Default (recommended)")
    }

    @Test func menusKeepTheirItemsWhenOnlyTheChoiceChanges() async throws {
        let probe = try await initialized("14_set_permission_mode_set_model")
        defer { probe.tearDown() }
        let input = probe.chat.input
        probe.send("Reply with the word ok")
        #expect(await waitUntil { probe.chat.session.model == "claude-haiku-5-5" })
        let modes = input.modeMenu.itemArray, models = input.modelMenu.itemArray
        probe.chat.session.receive(.status(status: nil, permissionMode: .plan))
        probe.chat.session.receive(.sessionStarted(SessionInfo(sessionID: "s", model: "claude-sonnet-5-5", permissionMode: .plan, version: "")))
        #expect(input.modeMenu.titleOfSelectedItem == "Plan")
        #expect(input.modelMenu.titleOfSelectedItem == "Sonnet")
        #expect(zip(modes, input.modeMenu.itemArray).allSatisfy { $0 === $1 } && modes.count == input.modeMenu.numberOfItems)
        #expect(zip(models, input.modelMenu.itemArray).allSatisfy { $0 === $1 } && models.count == input.modelMenu.numberOfItems)
    }
}
