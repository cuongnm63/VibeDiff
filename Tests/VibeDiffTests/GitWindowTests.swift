import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

/// A window on `feature`, which and `main` both go on from one commit; `origin` is a bare repository beside it.
@Suite(.serialized) @MainActor
struct GitWindowTests {
    private final class Probe {
        let fixture = WindowFixture()
        let controller: ProjectWindowController
        let origin: URL
        var menu: NSMenu?

        init(conflict: Bool = false, command: String? = nil) {
            origin = fixture.folder.deletingLastPathComponent().appendingPathComponent(fixture.folder.lastPathComponent + "-origin.git")
            fixture.makeRepo(changing: ["a.txt": []])
            fixture.git(["init", "-q", "--bare", "-b", "main", origin.path])
            fixture.git(["remote", "add", "origin", origin.path])
            fixture.git(["push", "-q", "-u", "origin", "main"])
            for (branch, file, text) in [("feature", "a.txt", "ours\n"), ("main", conflict ? "a.txt" : "b.txt", "theirs\n")] {
                fixture.git(["switch", "-q"] + (branch == "main" ? [branch] : ["-c", branch]))
                fixture.write(file, text)
                fixture.git(["add", "-A"])
                fixture.git(["commit", "-q", "-m", "work on \(branch)"])
            }
            fixture.git(["switch", "-q", "feature"])
            controller = fixture.open(command: command)
            controller.model.switchEnvironment = {
                ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
                 "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]
            }
            controller.popUpMenu = { [weak self] menu, _, _ in self?.menu = menu }
        }

        func tearDown() {
            fixture.tearDown()
            try? FileManager.default.removeItem(at: origin)
        }

        var button: HeaderButton { controller.branchButton }
        var sheet: NSWindow? { controller.window?.attachedSheet }
        var sheetText: String {
            func texts(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }
            return sheet?.contentView.map(texts)?.joined(separator: "\n") ?? ""
        }
        var sheetButtons: [NSButton] {
            func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
            return sheet?.contentView.map(buttons) ?? []
        }

        func ready() async -> Bool { await waitUntil { self.controller.model.head == .branch("feature") && self.controller.model.isWatching } }
        func shownSheet() async -> Bool { await waitUntil { self.sheet != nil } }
        func answer(_ yes: Bool) {
            if let sheet { controller.window?.endSheet(sheet, returnCode: yes ? .alertFirstButtonReturn : .alertSecondButtonReturn) }
        }

        func choose(_ title: String) {
            guard let item = menu?.items.first(where: { $0.title == title }), item.isEnabled else { Issue.record("no \(title)"); return }
            (item.target as? MenuAction)?.choose(nil)
        }

        /// Opens the branches and the box of one of them, as a click does.
        func openBox(of branch: String) async throws -> FilterListView {
            controller.switchBranch(nil)
            let list = try #require(controller.dropdown?.list)
            list.popUpMenu = { [weak self] menu, _, _ in self?.menu = menu }
            #expect(await waitUntil { !list.rows.isEmpty })
            let row = try #require(list.shown.firstIndex { $0.id.hasSuffix("/" + branch) && $0.isOpen == nil })
            list.hover(row)
            #expect(list.openMenu(row))
            return list
        }

        func commit(_ name: String, in folder: URL? = nil) -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", (folder ?? fixture.folder).path, "rev-parse", name]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try? process.run()
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
    }

    @Test func theBranchesAreInFoldersUntilSomethingIsTyped() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        for name in ["fix/price", "feat/cart/total", "feat/login", "Alpha"] { probe.fixture.git(["branch", name]) }
        #expect(await probe.ready())
        probe.controller.switchBranch(nil)
        let list = try #require(probe.controller.dropdown?.list)
        func names() -> [String] { list.shown.map { String(repeating: " ", count: $0.depth) + $0.title } }
        let closed = ["Local", " feat", " fix", " Alpha", " feature", " main", "Remote", " origin", "  main"]
        #expect(await waitUntil { names() == closed })
        // Nothing is marked before the pointer or a key goes there.
        #expect(list.selected == nil && list.shown[4].isCurrent && list.shown[1].trailing == "2")
        for _ in 0..<2 { list.doCommand(by: #selector(NSResponder.moveDown(_:))) }
        list.doCommand(by: #selector(NSResponder.moveRight(_:)))
        #expect(names().prefix(4) == ["Local", " feat", "  cart", "  login"] && list.selected?.title == "feat")
        list.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(names() == closed && probe.controller.dropdown?.isVisible == true)

        type(list, "total")
        #expect(names() == ["feat/cart/total"])
        list.clearFilter()
        #expect(names() == closed)
        // A folder stays open for the next time.
        list.onToggle(list.shown[2])
        probe.controller.dropdown?.close()
        probe.controller.switchBranch(nil)
        let again = try #require(probe.controller.dropdown?.list)
        #expect(await waitUntil { again.shown.contains { $0.title == "price" } })
    }

    @Test func theBranchesOfASubmoduleStandBelowIt() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        probe.fixture.git(["-c", "protocol.file.allow=always", "submodule", "-q", "add", probe.origin.path, "lib"])
        probe.fixture.git(["commit", "-q", "-m", "use lib"])
        probe.fixture.git(["-C", "lib", "branch", "tea"])
        #expect(await waitUntil { probe.controller.hasSubmodules })
        probe.controller.switchBranch(nil)
        let dropdown = try #require(probe.controller.dropdown), list = dropdown.list
        func index(_ title: String, _ depth: Int) -> Int? { list.shown.firstIndex { $0.title == title && $0.depth == depth } }
        #expect(await waitUntil { index("tea", 2) != nil })
        let lib = try #require(index("lib", 1))
        let main = try #require(index("main", 2))
        #expect(list.shown[lib].isOpen == true && list.shown[main].isCurrent)
        dropdown.showActions(ofRow: lib)
        #expect(dropdown.side?.buttons.map(\.title).prefix(2) == ["Pull", "Push\u{2026}"])
        // Typing finds them too, and says where they are.
        type(list, "tea")
        #expect(list.shown.map(\.detail) == ["lib"])
        list.clearFilter()
        list.onToggle(list.shown[lib])
        #expect(index("tea", 2) == nil && list.shown[lib].isOpen == false)
        list.onToggle(list.shown[lib])
        dropdown.showActions(ofRow: try #require(index("tea", 2)))
        #expect(dropdown.side?.buttons.first?.title == "Switch")
        click(try #require(dropdown.side?.buttons.first))
        #expect(await waitUntil { probe.button.name == "Switched lib" })
        #expect(try await probe.controller.model.read { try await $0.repository("lib").head() } == .branch("tea"))
    }

    @Test func thePointerOnABranchShowsWhatCanBeDone() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        probe.controller.switchBranch(nil)
        let dropdown = try #require(probe.controller.dropdown), list = dropdown.list
        #expect(await waitUntil { list.shown.contains { $0.title == "main" } })
        let main = try #require(list.shown.firstIndex { $0.id == "refs/heads/main" })
        list.hover(main)
        #expect(list.selected?.title == "main" && dropdown.side == nil)
        #expect(await waitUntil { dropdown.side?.buttons.map(\.title).prefix(3) == ["Switch", "Merge", "Rebase"] })
        let side = try #require(dropdown.side)
        #expect(side.isVisible && !side.canBecomeKey && side.frame.minX >= dropdown.frame.maxX || side.frame.maxX <= dropdown.frame.minX)
        // On the way there the row stays marked, and it stays open while the pointer is on it.
        list.hover(-1)
        side.onPointer(true)
        await pump(0.6)
        #expect(dropdown.side === side && list.selected?.title == "main")
        side.onPointer(false)
        #expect(await waitUntil { dropdown.side == nil })
        // A folder has nothing to offer.
        list.hover(0)
        await pump(0.4)
        #expect(dropdown.side == nil)
        dropdown.showActions(ofRow: main)
        click(try #require(dropdown.side?.buttons[1]))
        #expect(!dropdown.isVisible && dropdown.side == nil)
        #expect(await waitUntil { probe.button.name == "Merged" })
    }

    @Test func aBranchOffersWhatCanBeDoneWithIt() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        let list = try await probe.openBox(of: "main")
        #expect(probe.menu?.items.map(\.title) == ["Switch", "Merge", "Rebase", "Compare with feature", "", "New Branch from Here\u{2026}", "Rename\u{2026}", "Delete\u{2026}"])
        #expect(probe.controller.dropdown?.actions.map(\.title) == ["Commit\u{2026}", "Pull\u{2026}", "Push\u{2026}", "Fetch", "New Branch\u{2026}", "Stash Changes\u{2026}", "Stashes\u{2026}"])
        // The arrow key opens the same box; Return would switch.
        probe.menu = nil
        list.doCommand(by: #selector(NSResponder.moveRight(_:)))
        #expect(probe.menu?.items.first?.title == "Switch")

        probe.choose("Merge")
        #expect(probe.controller.dropdown?.isVisible == false)
        #expect(await waitUntil { probe.button.name == "Merged" })
        #expect(FileManager.default.fileExists(atPath: probe.fixture.folder.appendingPathComponent("b.txt").path))
        #expect(probe.sheet == nil)
        #expect(await waitUntil { probe.button.name == "feature" })
    }

    @Test func theRemoteVersionOfALocalBranchCanBeMergedButNotSwitchedTo() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        // The local `main` has one commit more.
        let list = try await probe.openBox(of: "origin/main")
        #expect(probe.menu?.items.map(\.title).prefix(2) == ["Merge", "Rebase"])
        probe.menu = nil
        list.onChoose(try #require(list.shown.first { $0.id == "refs/remotes/origin/main" }))
        #expect(probe.controller.dropdown?.isVisible == true && probe.controller.model.head == .branch("feature"))
    }

    @Test func rebasesAndSaysWhenNothingIsToDo() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        _ = try await probe.openBox(of: "main")
        probe.choose("Rebase")
        #expect(await waitUntil { probe.button.name == "Rebased" })
        _ = try await probe.openBox(of: "main")
        probe.choose("Rebase")
        #expect(await waitUntil { probe.button.name == "Up to date" })
    }

    @Test func pullAsksWhereFromAndReturnTakesIt() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        let other = probe.origin.deletingLastPathComponent().appendingPathComponent(probe.origin.lastPathComponent + "-other")
        defer { try? FileManager.default.removeItem(at: other) }
        let git = probe.fixture.git
        git(["push", "-q", "-u", "origin", "feature"])
        git(["clone", "-q", "-b", "feature", probe.origin.path, other.path])
        git(["-C", other.path, "-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "from elsewhere"])
        git(["-C", other.path, "push", "-q"])
        #expect(!probe.button.hasNews)
        #expect(await probe.controller.model.fetchQuietly())
        #expect(await waitUntil { probe.button.hasNews } && probe.controller.model.newCommits == 1)
        #expect(await !probe.controller.model.fetchQuietly())

        probe.controller.switchBranch(nil)
        let list = try #require(probe.controller.dropdown?.list)
        #expect(await waitUntil { list.shown.first { $0.isCurrent }?.news == "\u{2193} 1" })

        probe.controller.pull(nil)
        #expect(await probe.shownSheet())
        var sheet = try #require(probe.sheet?.contentViewController as? PullSheet)
        #expect(probe.sheetText.contains("Pull to feature") && sheet.remoteField.title == "origin" && sheet.branchField.title == "feature")
        #expect(sheet.pullButton.keyEquivalent == "\r")
        #expect(await waitUntil { sheet.status.stringValue == "1 commit to pull." })
        click(sheet.pullButton)
        #expect(await waitUntil { probe.commit("HEAD") == probe.commit("feature", in: probe.origin) && !probe.button.hasNews })
        #expect(await waitUntil { probe.sheet == nil && probe.controller.model.activity == nil })

        // From another branch, which typing finds.
        git(["-C", other.path, "switch", "-q", "main"])
        git(["-C", other.path, "-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "on main"])
        git(["-C", other.path, "push", "-q"])
        probe.controller.pull(nil)
        #expect(await probe.shownSheet())
        sheet = try #require(probe.sheet?.contentViewController as? PullSheet)
        sheet.openBranches(typing: "mai")
        let branches = try #require(sheet.dropdown?.list)
        #expect(branches.shown.map(\.title) == ["main"])
        branches.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(sheet.branchField.title == "main")
        #expect(await waitUntil { sheet.status.stringValue.hasPrefix("1 commit to pull, and feature has") })
        sheet.toggle(.alwaysMerge)
        #expect(sheet.chips[.rebase]?.isEnabled == false && sheet.chips[.noCommit]?.isEnabled == true && sheet.command.stringValue == "git pull --no-ff origin main")
        click(sheet.pullButton)
        #expect(await waitUntil { probe.commit("HEAD^2") == probe.commit("main", in: probe.origin) })
    }

    @Test func pushAlwaysAsksFirst() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        probe.button.onSecondaryClick?()
        #expect(probe.menu?.items.map(\.title) == ["Commit\u{2026}", "Pull\u{2026}", "Push\u{2026}", "Fetch", "New Branch\u{2026}", "Stash Changes\u{2026}", "Stashes\u{2026}"])
        probe.choose("Push\u{2026}")
        #expect(await probe.shownSheet())
        #expect(probe.sheetText.contains("Push \u{201C}feature\u{201D} to origin?") && probe.sheetText.contains("work on feature"))
        probe.answer(false)
        await pump(0.5)
        #expect(probe.commit("refs/heads/feature", in: probe.origin).hasPrefix("refs/"))

        probe.controller.pushBranch(nil)
        #expect(await probe.shownSheet())
        probe.answer(true)
        #expect(await waitUntil { probe.button.name == "Pushed" })
        #expect(probe.commit("refs/heads/feature", in: probe.origin) == probe.commit("HEAD"))

        probe.controller.pushBranch(nil)
        #expect(await waitUntil { probe.button.name == "Nothing to push" })
        #expect(probe.sheet == nil)
    }

    @Test func commitAndPushCommitsAndThenAsks() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        #expect(await probe.ready())
        let before = probe.commit("HEAD")
        probe.fixture.write("a.txt", "more\n")
        #expect(await waitUntil { probe.controller.model.files.count == 1 })
        probe.button.onSecondaryClick?()
        probe.choose("Commit\u{2026}")
        let pane = probe.controller.changes.commitView
        #expect(await waitUntil { probe.controller.window?.firstResponder === pane.textView })
        pane.textView.insertText("Say more", replacementRange: NSRange(location: 0, length: 0))
        click(pane.pushButton)
        #expect(await probe.shownSheet())
        #expect(probe.sheetText.contains("Push \u{201C}feature\u{201D} to origin?") && probe.sheetText.contains("Say more"))
        probe.answer(false)
        await pump(0.5)
        // Committed, and not pushed without the answer.
        #expect(probe.commit("HEAD") != before && probe.commit("refs/heads/feature", in: probe.origin).hasPrefix("refs/"))
    }

    @Test func forcePushAsksAndReturnDoesNotDoIt() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        probe.fixture.git(["push", "-q", "-u", "origin", "feature"])
        let before = probe.commit("HEAD")
        probe.fixture.git(["commit", "-q", "--amend", "-m", "said better", "--allow-empty"])
        probe.fixture.write("a.txt", "other\n")
        probe.fixture.git(["commit", "-q", "-a", "--amend", "-m", "done differently"])
        #expect(await probe.ready())
        probe.controller.pushBranch(nil)
        #expect(await probe.shownSheet())
        #expect(probe.sheetText.contains("Force push") && probe.sheetText.contains("work on feature"))
        let force = try #require(probe.sheetButtons.first { $0.title == "Force Push" })
        #expect(force.keyEquivalent.isEmpty && force.hasDestructiveAction)
        probe.answer(false)
        await pump(0.5)
        #expect(probe.commit("refs/heads/feature", in: probe.origin) == before)

        probe.controller.pushBranch(nil)
        #expect(await probe.shownSheet())
        probe.answer(true)
        #expect(await waitUntil { probe.button.name == "Pushed" })
        #expect(probe.commit("refs/heads/feature", in: probe.origin) == probe.commit("HEAD"))
    }

    @Test func thePushQuestionWaitsForAnotherOne() async throws {
        let probe = Probe(command: "/bin/sleep 30")
        defer { probe.tearDown() }
        #expect(await probe.ready())
        #expect(await waitUntil { probe.controller.hasRunningCommand })
        probe.controller.pushBranch(nil)
        probe.controller.panel.focus()
        probe.controller.closeTab(in: nil)
        #expect(probe.sheetText.contains("Close"))
        #expect(await waitUntil { probe.controller.model.activity == nil })
        await pump(0.3)
        probe.answer(false)
        #expect(await waitUntil { probe.sheetText.contains("Push \u{201C}feature\u{201D}") })
    }

    @Test func mainIsNeverForced() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        probe.fixture.git(["switch", "-q", "main"])
        probe.fixture.git(["push", "-q", "origin", "main"])
        probe.fixture.git(["commit", "-q", "--amend", "-m", "other words"])
        #expect(await waitUntil { probe.controller.model.head == .branch("main") })
        probe.controller.pushBranch(nil)
        #expect(await probe.shownSheet())
        #expect(probe.sheetText.contains("never force pushes") && !probe.sheetButtons.contains { $0.title == "Force Push" })
    }

    @Test func aConflictIsMarkedAndCanBeContinued() async throws {
        let probe = Probe(conflict: true)
        defer { probe.tearDown() }
        #expect(await probe.ready())
        _ = try await probe.openBox(of: "main")
        probe.choose("Merge")
        #expect(await probe.shownSheet())
        #expect(probe.sheetText.contains("1 file is in conflict"))
        probe.answer(true)
        #expect(await waitUntil { probe.button.name == "Merging" && probe.controller.changes.list.rows.first?.mark == .conflicted })
        _ = try await probe.openBox(of: "main")
        #expect(probe.menu?.items.filter { !$0.isEnabled && !$0.isSeparatorItem }.map(\.title) == ["Switch", "Merge", "Rebase", "New Branch from Here\u{2026}"])
        probe.controller.dropdown?.close()
        probe.controller.showBranchMenu()
        #expect(probe.menu?.items.map(\.title) == ["Continue Merge", "Abort Merge\u{2026}"])

        probe.choose("Continue Merge")
        #expect(await probe.shownSheet())
        #expect(probe.sheetText.contains("conflict markers"))
        probe.answer(true)
        probe.fixture.write("a.txt", "both\n")
        #expect(await waitUntil { probe.sheet == nil })
        probe.controller.continueGitOperation(nil)
        #expect(await waitUntil { probe.button.name == "Merged" && probe.controller.model.operation == nil })
    }

    @Test func abortAsksFirst() async throws {
        let probe = Probe(conflict: true)
        defer { probe.tearDown() }
        let before = probe.commit("HEAD")
        #expect(await probe.ready())
        _ = try await probe.openBox(of: "main")
        probe.choose("Rebase")
        #expect(await probe.shownSheet())
        probe.answer(true)
        #expect(await waitUntil { probe.button.name == "Rebasing" && probe.sheet == nil })
        probe.controller.abortGitOperation(nil)
        #expect(await probe.shownSheet())
        probe.answer(false)
        await pump(0.3)
        #expect(probe.controller.model.operation != nil)
        probe.controller.abortGitOperation(nil)
        #expect(await probe.shownSheet())
        probe.answer(true)
        #expect(await waitUntil { probe.button.name == "Aborted" })
        #expect(probe.commit("refs/heads/feature") == before && probe.commit("HEAD") == before)
    }

    @Test func mergingAsksWhileACommandRuns() async throws {
        let probe = Probe(command: "/bin/sleep 30")
        defer { probe.tearDown() }
        #expect(await probe.ready())
        #expect(await waitUntil { probe.controller.hasRunningCommand })
        let before = probe.commit("HEAD")
        _ = try await probe.openBox(of: "main")
        probe.choose("Merge")
        #expect(await probe.shownSheet())
        #expect(probe.commit("HEAD") == before)
        probe.answer(true)
        #expect(await waitUntil { probe.button.name == "Merged" })
    }

    @Test func aFetchCanBeStoppedAtTheButton() async throws {
        let probe = Probe()
        defer { probe.tearDown() }
        probe.fixture.git(["remote", "set-url", "origin", "ssh://nowhere.invalid/x"])
        #expect(await probe.ready())
        let environment = await probe.controller.model.switchEnvironment()
        probe.controller.model.switchEnvironment = { environment.merging(["GIT_SSH_COMMAND": "sleep 60 #", "GIT_SSH_VARIANT": "simple"]) { $1 } }
        probe.controller.fetchRemotes(nil)
        #expect(await waitUntil { probe.button.name == "Fetching\u{2026}" })
        #expect(probe.button.isEnabled)
        await pump(0.5)
        probe.controller.switchBranch(nil)
        #expect(probe.menu?.items.map(\.title) == ["Stop Fetching"])
        probe.choose("Stop Fetching")
        #expect(await waitUntil { probe.button.name == "Stopped" })
        #expect(probe.sheet == nil)
    }
}
