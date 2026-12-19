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

        init() throws {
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
            })
            controller.accounts.home = fixture.folder.path
        }

        var button: HeaderButton { controller.rightPane.accountButton }
        var titles: [String] { controller.accountMenu().items.map(\.title) }

        func choose(_ title: String) throws {
            let item = try #require(controller.accountMenu().items.first { $0.title == title })
            (item.representedObject as? MenuAction)?.choose(nil)
        }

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
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!, home = probe.fixture.folder.path
        #expect(probe.button.name == "Default" && controller.chat.account == nil)
        let first = controller.chat
        first.input.textView.insertText("Not sent yet", replacementRange: NSRange(location: 0, length: 0))
        first.input.add(.file(path: "a.ts", isDeleted: false))

        try probe.choose("Add Account\u{2026}")
        try await probe.answer("  Work ")
        #expect(await waitUntil { probe.button.name == "Work" })
        // An unused chat is replaced, with what was typed in it.
        #expect(controller.chat !== first && controller.rightPane.chats.count == 1)
        #expect(controller.chat.account?.folder == home + "/.claude-work" && controller.chat.input.textView.string == "Not sent yet" && controller.chat.input.attachments.count == 1)
        #expect(controller.project.account == controller.accounts.all.first?.id)
        // It is logged in already, so no terminal opens; nothing was made on the disk.
        await pump(1)
        #expect(controller.panel.tabs.isEmpty && !FileManager.default.fileExists(atPath: home + "/.claude-work"))

        // A new window of the project begins with it; another project does not.
        let again = probe.fixture.open(command: nil), other = probe.fixture.open(command: nil, subfolder: "other")
        #expect(again.chat.account?.name == "Work" && other.chat.account == nil)
    }

    @Test func aConversationKeepsItsAccount() async throws {
        let probe = try ChatProbe("01_plain_text")
        defer { probe.tearDown() }
        let controller = probe.controller!
        controller.accounts.home = probe.fixture.folder.path
        let work = controller.accounts.add("Work")
        probe.send("Hello")
        #expect(await waitUntil { controller.chat.session.hasConversation })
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

    @Test func theMenuSaysWhoIsLoggedIn() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        let controller = probe.controller!
        let work = controller.accounts.add("Work")
        _ = controller.accounts.add("Personal")
        controller.use(work)
        let menu = controller.accountMenu()
        #expect(menu.items.map(\.title) == ["Default", "Work", "Personal", "", "Add Account\u{2026}", "Log In to \u{201C}Work\u{201D}", "Rename \u{201C}Work\u{201D}\u{2026}", "Remove \u{201C}Work\u{201D}\u{2026}"])
        #expect(menu.items.map(\.state).prefix(3) == [.off, .on, .off])
        #expect(await waitUntil { menu.items.prefix(3).map(\.subtitle) == ["Not logged in", "work@example.com", "Not logged in"] })
        #expect(controller.accountMenu().items[1].subtitle == "work@example.com")
        try probe.choose("Remove \u{201C}Work\u{201D}\u{2026}")
        try await probe.answer(nil)
        #expect(await waitUntil { probe.button.name == "Default" })
        #expect(controller.accounts.all.map(\.name) == ["Personal"] && probe.titles.count == 5)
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
        try probe.choose("Add Account\u{2026}")
        try await probe.answer("Home")
        #expect(await shown("login for [\(home)/.claude-home]"))
        // In a terminal of the account, the shell's own login is still the one that is asked for.
        controller.logIn(to: nil)
        #expect(await waitUntil { controller.panel.terminals.count == 2 })
        #expect(await shown("login for []"))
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
