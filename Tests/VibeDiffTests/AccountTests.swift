import AppKit
import Testing
import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct AccountTests {
    /// A window whose `claude` only answers `auth status`: logged in where the config folder ends with "work".
    private final class Probe {
        let fixture = WindowFixture()
        let tools: TemporaryFolder
        var folders: [String?] = []
        private(set) var controller: ProjectWindowController!

        init(monitor: AccountMonitor = AccountMonitor(), hidesPane: Bool = false) throws {
            if hidesPane { WindowLayoutStore(storage: fixture.storage).sideCollapsed = true }
            tools = try TemporaryFolder()
            let claude = try tools.executable("claude")
            let script = """
            #!/bin/sh
            if [ "$1 $2" = "auth status" ]; then
              case "$CLAUDE_CONFIG_DIR" in *work) echo '{"email":"work@example.com"}';; *) echo '{"authMethod":"none"}'; exit 1;; esac
            elif [ "$1 $2" = "auth login" ]; then echo "login for [$CLAUDE_CONFIG_DIR]"
            else cat > /dev/null; fi
            """
            try script.write(to: claude, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
            controller = fixture.open(command: nil, chat: { [folder = fixture.folder] session in
                ClaudeLaunch.prepare(folder: folder, session: session, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path)
            }, monitor: monitor)
            controller.accounts.home = fixture.folder.path
        }

        var button: HeaderButton { controller.rightPane.accountButton }
        /// The open list of accounts.
        func list() throws -> AccountPanel {
            if controller.accountPanel?.parent == nil { controller.showAccounts(nil) }
            return try #require(controller.accountPanel)
        }

        func row(_ name: String) throws -> AccountRow { try #require(try list().rows.first { $0.choice.name == name }) }
        func add() throws { click(try list().addButton) }

        /// Fills in the name that is asked for and takes the first button.
        func answer(_ name: String?) async throws {
            let window = controller.window!
            #expect(await waitUntil { window.attachedSheet != nil })
            let sheet = try #require(window.attachedSheet)
            if let name { (sheet.firstResponder as? NSTextView)?.insertText(name, replacementRange: NSRange(location: 0, length: 1000)) }
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            #expect(await waitUntil { window.attachedSheet == nil })
        }
    }

    @Test func aProjectUsesTheAccountThatWasAddedForIt() async throws {
        let probe = try Probe(hidesPane: true)
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!, home = probe.fixture.folder.path
        #expect(probe.button.name == "Default" && controller.chat.account == nil)
        let first = controller.chat

        try probe.add()
        try await probe.answer("  Work ")
        #expect(await waitUntil { probe.button.name == "Work" })
        // The list is beside the chats, so the first one was opened with it and keeps its account.
        #expect(controller.rightPane.chats.count == 2 && controller.rightPane.chats[0] === first && first.account == nil)
        #expect(controller.chat.account?.folder == home + "/.claude-work")
        #expect(controller.project.account == controller.accounts.all.first?.id)
        // It is logged in already, so no terminal opens; nothing was made on the disk.
        await pump(1)
        #expect(controller.panel.tabs.isEmpty && !FileManager.default.fileExists(atPath: home + "/.claude-work"))

        // A new window of the project begins with it; another project does not.
        let again = probe.fixture.open(command: nil), other = probe.fixture.open(command: nil, subfolder: "other")
        #expect(again.chat.account?.name == "Work" && other.chat.account == nil)
    }

    @Test func aChatThatHasNotStartedTakesTheAccount() throws {
        let probe = try Probe(hidesPane: true)
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!, first = controller.chat, work = controller.accounts.add("Work")
        controller.use(work)
        #expect(controller.chat === first && controller.rightPane.chats.count == 1 && first.account == work)
    }

    @Test func aConversationKeepsItsAccount() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        let controller = probe.controller!
        controller.accounts.home = probe.fixture.folder.path
        let work = controller.accounts.add("Work")
        #expect(await probe.started())
        let old = controller.chat
        controller.use(work)
        #expect(controller.rightPane.chats.count == 2 && controller.rightPane.chats[0] === old && old.account == nil)
        #expect(controller.chat.account == work && controller.rightPane.accountButton.name == "Work")
        // The button says whose chat is shown.
        controller.rightPane.show(old)
        #expect(controller.rightPane.accountButton.name == "Default")
        controller.accounts.rename(work, to: "Company")
        #expect(controller.rightPane.chats[1].account?.name == "Company")
        controller.accounts.remove(work)
        #expect(controller.rightPane.chats.count == 2 && controller.rightPane.chats.allSatisfy { $0.account == nil })
    }

    @Test func theListSaysWhoIsLoggedIn() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!
        let work = controller.accounts.add("Work")
        _ = controller.accounts.add("Personal")
        controller.use(work)
        let list = try probe.list()
        #expect(list.rows.map(\.choice.name) == ["Default", "Work", "Personal"] && list.rows.map(\.choice.isCurrent) == [false, true, false])
        #expect(await waitUntil { list.rows.map(\.choice.login) == ["Not logged in", "work@example.com", "Not logged in"] })
        // What the shell has can be neither renamed nor removed.
        #expect(list.rows.map(\.renameButton.isHidden) == [true, false, false] && list.rows.map(\.removeButton.isHidden) == [true, false, false])
        // It is as wide as its button lets it be, and a second click on that closes it.
        #expect(list.frame.width == 250 && probe.button.isOpen)
        controller.showAccounts(nil)
        #expect(!list.isVisible && !probe.button.isOpen)

        click(try probe.row("Personal").renameButton)
        try await probe.answer("Home")
        #expect(await waitUntil { controller.accounts.all.map(\.name) == ["Work", "Home"] })
        click(try probe.row("Work").removeButton)
        try await probe.answer(nil)
        #expect(await waitUntil { controller.accounts.all.map(\.name) == ["Home"] })
        // Its chat still runs with it; the next one does not.
        #expect(controller.chat.account?.id == work.id)
        controller.newChat(nil)
        #expect(controller.chat.account == nil && probe.button.name == "Default")
        click(try probe.row("Home"))
        #expect(controller.chat.account?.name == "Home" && controller.accountPanel?.isVisible == false)
    }

    @Test func loggingInOpensATerminalForThatAccount() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!, home = probe.fixture.folder.path
        func shown(_ text: String) async -> Bool {
            await waitUntil {
                guard let view = controller.terminal.terminalView else { return false }
                view.selectAll()
                return (view.getSelection() ?? "").replacingOccurrences(of: "\n", with: "").contains(text)
            }
        }
        // Not logged in yet, so the login follows by itself.
        try probe.add()
        try await probe.answer("Home")
        #expect(await shown("login for [\(home)/.claude-home]"))
        // In a terminal of the account, the shell's own login is still the one that is asked for.
        controller.logIn(to: nil)
        #expect(await waitUntil { controller.panel.terminals.count == 2 })
        #expect(await shown("login for []"))
    }

    @Test func theAccountStandsBesideTheChats() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!, pane = controller.rightPane, work = controller.accounts.add("Work for a company with a long name")
        #expect(probe.button.isDescendant(of: pane.bar) && probe.button.name == "Default")
        controller.use(work)
        #expect(probe.button.name == work.name)
        try probe.list().close()
        #expect(await waitUntil { probe.button.toolTip == "The Claude account of the chat: Not logged in" })
        // In the narrowest pane the name is cut, and the tabs keep their room.
        controller.split.splitView.setPosition(controller.split.splitView.bounds.width - 280, ofDividerAt: 0)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(pane.view.bounds.width < 300 && probe.button.title.contains("\u{2026}"))
        #expect(pane.bar.addButton.frame.maxX < probe.button.frame.minX && probe.button.frame.maxX <= pane.bar.bounds.width)
        // The list opens the pane where the button is.
        controller.split.sideItem.isCollapsed = true
        #expect(try probe.list().isVisible && !controller.split.sideItem.isCollapsed)
    }

    @Test func chatsAskOnlyWhereItIsAllowed() async throws {
        for isAutomatic in [true, false] {
            let monitor = AccountMonitor(isAutomatic: isAutomatic)
            let fixture = WindowFixture(), fakes = try TemporaryFolder()
            defer { fixture.tearDown() }
            let claude = try FakeClaude().install(in: fakes.url)
            var launches = 0
            let controller = fixture.open(command: nil, chat: { [folder = fixture.folder] session in
                launches += 1
                // The first is the chat; whoever asks for the login gets no answer.
                return launches == 1 ? ClaudeLaunch.prepare(folder: folder, session: session, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path) : .failure(.notFound)
            }, monitor: monitor)
            controller.showSidePane(nil)
            #expect(await waitUntil { controller.chat.isRunning })
            await pump(0.3)
            #expect(launches == (isAutomatic ? 2 : 1))
        }
    }

    @Test func namesAndFoldersAreTakenOnce() {
        let accounts = ClaudeAccounts(storage: MemoryStorage())
        accounts.home = "/h"
        let first = accounts.add("C\u{F4}ng ty")
        #expect(!accounts.accepts("") && !accounts.accepts("default") && !accounts.accepts("c\u{F4}ng TY") && accounts.accepts("C\u{F4}ng ty", for: first))
        #expect(accounts.add("Cong ty").folder == "/h/.claude-cong-ty-2" && accounts.all.count == 2)
    }

    @Test func theDatabaseTakesOverTheOldSettingsOnce() throws {
        let folder = try TemporaryFolder(), suite = "vibediff-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let layout = WindowLayoutStore(storage: defaults), recent = RecentProjects(storage: defaults)
        layout.windowFrame = NSRect(x: 1, y: 2, width: 300, height: 400)
        layout.changesWidth = 250
        layout.sideCollapsed = true
        recent.note(URL(fileURLWithPath: "/a/b"), at: Date(timeIntervalSince1970: 5))
        defaults.set("other", forKey: "ClaudePath")
        let file = folder.url.appendingPathComponent("VibeDiff.db")
        do {
            let database = SettingsDatabase.shared(at: file, importing: defaults), taken = WindowLayoutStore(storage: database)
            #expect(taken.windowFrame == layout.windowFrame && taken.changesWidth == 250 && taken.sideCollapsed && database.read("ClaudePath") == nil)
            #expect(RecentProjects(storage: database).entries == recent.entries)
            taken.changesWidth = 300
        }
        #expect(WindowLayoutStore(storage: SettingsDatabase.shared(at: file, importing: defaults)).changesWidth == 300)
        #expect(SettingsDatabase.shared(at: URL(fileURLWithPath: "/dev/null/x.db"), importing: defaults) === defaults)
    }
}
