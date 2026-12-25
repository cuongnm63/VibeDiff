import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct FileTabTests {
    private func opened(_ fixture: WindowFixture, files: [String: [Int]] = ["a.ts": [30], "b.ts": [30], "c.ts": [30]], command: String? = nil,
                        chat: @escaping ClaudeLaunch.Launcher = WindowFixture.noClaude) async -> ProjectWindowController {
        fixture.makeRepo(lines: 400, changing: files)
        let controller = fixture.open(command: command, chat: chat)
        controller.model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"] }
        #expect(await waitUntil { controller.model.files.count == files.count && controller.code.isShowingCode })
        return controller
    }

    private func click(_ path: String, _ controller: ProjectWindowController) {
        controller.changes.list.onOpen(TreeRow(id: path, name: path))
    }

    private func titles(_ controller: ProjectWindowController) -> [String] { controller.fileTabs.bar.tabs.map(\.item.title) }
    private func shown(_ controller: ProjectWindowController) -> String? { controller.fileTabs.shown?.path }

    @Test func aClickOpensATabAndTheKeyboardUsesAPassingOne() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        // The file a window shows by itself.
        #expect(titles(controller) == ["a.ts"] && controller.fileTabs.tabs[0].isPassing)
        click("b.ts", controller)
        #expect(titles(controller) == ["b.ts"] && !controller.fileTabs.tabs[0].isPassing)
        controller.nextFile(nil)
        #expect(titles(controller) == ["b.ts", "c.ts"] && controller.fileTabs.tabs[1].isPassing && controller.fileTabs.bar.tabs[1].item.isPassing)
        controller.previousFile(nil)
        controller.previousFile(nil)
        #expect(titles(controller) == ["b.ts", "a.ts"] && shown(controller) == "a.ts")
        // A double click keeps it.
        controller.fileTabs.bar.tabs[1].onKeep()
        click("c.ts", controller)
        click("b.ts", controller)
        #expect(titles(controller) == ["b.ts", "a.ts", "c.ts"] && shown(controller) == "b.ts" && controller.model.selection?.path == "b.ts")
    }

    @Test func closingShowsTheNeighbourAndTheLastOneLeavesNothing() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        for path in ["a.ts", "b.ts", "c.ts"] { click(path, controller) }
        click("b.ts", controller)
        let keyboard = Keyboard(controller)
        controller.code.focus()
        controller.window?.makeKey()
        keyboard.press("W", code: 13, [.command, .shift])
        #expect(titles(controller) == ["a.ts", "c.ts"] && shown(controller) == "c.ts" && controller.model.selection?.path == "c.ts")
        #expect(await waitUntil { controller.code.headerPath == "c.ts" && controller.code.isShowingCode })
        VibeDiffTests.click(controller.fileTabs.bar.tabs[0].closeButton)
        #expect(titles(controller) == ["c.ts"] && shown(controller) == "c.ts")
        controller.window?.makeKey()
        keyboard.press("W", code: 13, [.command, .shift])
        #expect(titles(controller).isEmpty && controller.model.selection == nil && controller.code.message == "Select a file")
        // Nothing left: the window stays.
        var beeps = 0
        controller.onBoundary = { beeps += 1 }
        controller.window?.makeKey()
        keyboard.press("W", code: 13, [.command, .shift])
        #expect(beeps == 1 && controller.window?.isVisible == true)
    }

    @Test func aTabRemembersItsPlace() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        click("a.ts", controller)
        controller.chooseMode(Keyboard(controller).modeItems[2])
        #expect(await waitUntil { controller.code.codeView.rows.count > 300 })
        controller.code.codeView.scrollToRow(200)
        click("b.ts", controller)
        #expect(await waitUntil { controller.code.headerPath == "b.ts" && controller.code.isShowingCode && !controller.code.isPreparing && controller.code.codeView.rows.count > 300 })
        #expect(controller.code.codeView.firstVisibleRow < 100)
        controller.code.focus()
        controller.previousTab(nil)
        #expect(await waitUntil { controller.code.headerPath == "a.ts" && controller.code.codeView.firstVisibleRow == 200 })
        // Closed and opened again, it starts at its first change.
        _ = controller.fileTabs.closeShown()
        click("a.ts", controller)
        #expect(await waitUntil { controller.code.headerPath == "a.ts" && controller.code.isShowingCode && !controller.code.isPreparing && controller.code.codeView.rows.count > 300 })
        #expect(controller.code.codeView.firstVisibleRow < 100)
    }

    @Test func aKeptFileStaysAfterACommitAndAPassingOneGoes() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        click("b.ts", controller)
        controller.nextFile(nil)
        #expect(titles(controller) == ["b.ts", "c.ts"])
        fixture.git(["commit", "-q", "-a", "-m", "done"])
        #expect(await waitUntil { controller.model.files.isEmpty && titles(controller) == ["b.ts"] })
        #expect(await waitUntil { shown(controller) == "b.ts" && controller.code.isShowingCode && controller.code.codeView.rows.count >= 400 })
    }

    @Test func aRenamedFileKeepsItsTab() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        click("b.ts", controller)
        fixture.git(["mv", "b.ts", "z.ts"])
        #expect(await waitUntil { titles(controller) == ["z.ts"] })
    }

    @Test(arguments: [true, false])
    func tabsOfTheOldAndTheNewNameBecomeOne(newIsShown: Bool) async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.showsUnversioned = true
        let controller = await opened(fixture)
        fixture.git(["commit", "-q", "-a", "-m", "done"])
        #expect(await waitUntil { controller.model.files.isEmpty })
        controller.openFile("b.ts", line: nil)
        try FileManager.default.moveItem(at: fixture.folder.appendingPathComponent("b.ts"), to: fixture.folder.appendingPathComponent("z.ts"))
        #expect(await waitUntil { controller.model.files.contains { $0.path == "z.ts" } })
        click("z.ts", controller)
        if !newIsShown { click("b.ts", controller) }
        #expect(titles(controller) == ["b.ts", "z.ts"])
        fixture.git(["add", "-A"])
        #expect(await waitUntil { titles(controller) == ["z.ts"] && shown(controller) == "z.ts" && controller.model.selection?.path == "z.ts" })
        #expect(controller.fileTabs.closeShown() && titles(controller).isEmpty && controller.model.selection == nil)
    }

    @Test func commandWInAPanelClosesThePanel() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        let about = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        about.isReleasedWhenClosed = false
        about.alphaValue = 0.01
        about.animationBehavior = .none
        about.orderFrontRegardless()
        controller.closeTab(in: about)
        #expect(await waitUntil { !about.isVisible })
        #expect(titles(controller).count == 1)
        controller.code.focus()
        controller.closeTab(in: controller.window)
        #expect(titles(controller).isEmpty)
    }

    @Test func filesOfTheSameNameShowTheirFolderAndOldTabsGo() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        var files: [String: [Int]] = ["one/index.ts": [1], "two/index.ts": [1]]
        for index in 0..<FileTabsViewController.limit { files["many/f\(index).ts"] = [1] }
        let controller = await opened(fixture, files: files)
        click("one/index.ts", controller)
        #expect(titles(controller) == ["index.ts"])
        click("two/index.ts", controller)
        #expect(titles(controller) == ["one/index.ts", "two/index.ts"])
        for index in 0..<FileTabsViewController.limit - 1 { click("many/f\(index).ts", controller) }
        #expect(controller.fileTabs.tabs.count == FileTabsViewController.limit && titles(controller).first == "index.ts")
    }

    @Test func namesHaveTheColorsOfTheirState() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.showsUnversioned = true
        let controller = await opened(fixture)
        fixture.write("new.ts", "x\n")
        #expect(await waitUntil { controller.changes.list.rows.first { $0.id == "new.ts" }?.mark == .untracked })
        controller.showFiles(nil)
        #expect(await waitUntil { controller.sidebar.files.list.rows.first { $0.id == "new.ts" }?.mark == .untracked })
        click("new.ts", controller)
        #expect(controller.fileTabs.bar.tabs.last?.item.mark == .untracked)
        fixture.git(["add", "new.ts"])
        #expect(await waitUntil { controller.sidebar.files.list.rows.first { $0.id == "new.ts" }?.mark == .added })
        #expect(controller.fileTabs.bar.tabs.last?.item.mark == .added)
        #expect(controller.sidebar.files.list.rows.first { $0.id == "a.ts" }?.mark == .modified)
    }

    // MARK: ⇧⌘W and ⇧⌘] elsewhere

    @Test func shiftCommandWClosesTheTabWhereTheKeyboardIs() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        click("a.ts", controller)
        let keyboard = Keyboard(controller)
        controller.newTerminal(nil)
        controller.newTerminal(nil)
        #expect(controller.panel.tabs.count == 2 && controller.panel.hasFocus)
        keyboard.press("}", code: 30, [.command, .shift])
        #expect(controller.panel.shown === controller.panel.tabs[0])
        keyboard.press("W", code: 13, [.command, .shift])
        #expect(await waitUntil { controller.panel.tabs.count == 1 || controller.window?.attachedSheet != nil })
        #expect(controller.panel.tabs.count == 1 && controller.rightPane.chats.count == 1 && titles(controller) == ["a.ts"])

        controller.rightPane.newChat()
        controller.rightPane.focus()
        #expect(controller.rightPane.hasFocus)
        keyboard.press("W", code: 13, [.command, .shift])
        #expect(controller.rightPane.chats.count == 1)
        var beeps = 0
        controller.onBoundary = { beeps += 1 }
        // A new chat takes the place of the only one.
        let only = controller.chat
        #expect(await waitUntil { only.hasStarted })
        keyboard.press("W", code: 13, [.command, .shift])
        #expect(controller.rightPane.chats.count == 1 && controller.chat !== only && beeps == 0 && titles(controller) == ["a.ts"])
        #expect(controller.window?.isVisible == true)
    }

    @Test func theTabsComeBack() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        for path in ["a.ts", "b.ts", "c.ts"] { click(path, controller) }
        controller.openFile("b.ts", line: nil)
        #expect(controller.project.openFiles == OpenFiles(paths: ["a.ts", "b.ts", "c.ts"], shown: "b.ts"))
        controller.window?.close()
        try? FileManager.default.removeItem(at: fixture.folder.appendingPathComponent("c.ts"))
        let again = fixture.open(command: nil)
        #expect(await waitUntil { titles(again) == ["a.ts", "b.ts"] && again.model.selection?.path == "b.ts" && again.code.isShowingCode })
        // The neighbour of a closed tab is shown, and after the last one nothing comes back.
        #expect(again.fileTabs.closeShown() && shown(again) == "a.ts" && again.model.selection?.path == "a.ts")
        #expect(again.fileTabs.closeShown() && again.project.openFiles == OpenFiles())
    }

    @Test func plusOpensATabOfTheKindWhereTheKeyboardIs() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture), keyboard = Keyboard(controller)
        controller.newTerminal(nil)
        #expect(keyboard.press("=", code: 24, .command) && controller.panel.terminals.count == 2)
        controller.rightPane.focus()
        let chats = controller.rightPane.chats.count
        #expect(keyboard.press("+", code: 24, [.command, .shift]) && controller.rightPane.chats.count == chats + 1)
        controller.code.focus()
        #expect(keyboard.press("=", code: 24, .command) && controller.finder.isOpen)
    }

    @Test func theOthersCloseTogether() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        for path in ["a.ts", "b.ts", "c.ts"] { click(path, controller) }
        let bar = controller.fileTabs.bar
        bar.onCloseOthers(bar.tabs[1].id)
        #expect(titles(controller) == ["b.ts"] && shown(controller) == "b.ts" && controller.model.selection?.path == "b.ts")
        for _ in 0..<3 { controller.rightPane.newChat() }
        let chat = controller.rightPane.chats[1]
        controller.rightPane.bar.onCloseOthers(ObjectIdentifier(chat))
        #expect(controller.rightPane.chats.count == 1 && controller.rightPane.current === chat)
        for _ in 0..<2 { controller.newTerminal(nil) }
        controller.showGitLog()
        let terminal = controller.panel.terminals[0]
        controller.panel.bar.onCloseOthers(ObjectIdentifier(terminal))
        #expect(controller.panel.tabs.count == 1 && controller.panel.shown === terminal)
    }

    @Test func aRunningTerminalAsksFirst() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture, command: "/bin/sleep 30")
        #expect(await waitUntil { controller.hasRunningCommand })
        controller.panel.focus()
        controller.closeTab(nil)
        #expect(controller.window?.attachedSheet != nil && controller.panel.tabs.count == 1)
        controller.window?.endSheet(controller.window!.attachedSheet!, returnCode: .alertSecondButtonReturn)
        await pump(0.3)
        #expect(controller.panel.tabs.count == 1)
        controller.closeTab(nil)
        controller.window?.endSheet(controller.window!.attachedSheet!, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { controller.panel.tabs.isEmpty })
    }

    // MARK: Go to File

    @Test func findsAFileByNameAndOpensItInATab() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("src/deep/quiet-name.ts", (1...300).map { "row \($0)\n" }.joined())
        fixture.git(["init", "-q", "-b", "main"])
        let controller = await opened(fixture)
        let keyboard = Keyboard(controller)
        keyboard.press("N", code: 45, [.command, .shift])
        let finder = controller.finder
        #expect(finder.isOpen && finder.paths.isEmpty)
        keyboard.type("quiet")
        #expect(await waitUntil { finder.paths == ["src/deep/quiet-name.ts"] })
        // In the middle of the window.
        let content = try #require(controller.window?.contentView)
        #expect(abs(finder.frame.midX - content.bounds.midX) < 1 && finder.frame.width == 620)
        keyboard.type(":250")
        #expect(await waitUntil { finder.isSettled && finder.paths.count == 1 })
        keyboard.enter()
        #expect(!finder.isOpen && shown(controller) == "src/deep/quiet-name.ts" && !controller.fileTabs.tabs.last!.isPassing)
        #expect(await waitUntil { controller.code.isShowingCode && controller.code.codeView.markedLine?.line == 249 })
        #expect(controller.window?.firstResponder === controller.code.codeView)
    }

    @Test func aFolderIsOpenedInFiles() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("src/deep/quiet-name.ts", "one\n")
        fixture.git(["init", "-q", "-b", "main"])
        let controller = await opened(fixture)
        let keyboard = Keyboard(controller), before = shown(controller)
        controller.goToFile(nil)
        keyboard.type("deep")
        #expect(await waitUntil { controller.finder.isSettled && controller.finder.paths.first == "src/deep/" })
        keyboard.enter()
        let list = controller.sidebar.files.list
        #expect(await waitUntil { list.selectedRow?.id == "src/deep/" && list.rows.contains { $0.id == "src/deep/quiet-name.ts" } })
        #expect(!controller.finder.isOpen && controller.sidebar.shown == .files && shown(controller) == before)
    }

    @Test func returnBeforeTheResultsOpensTheFirst() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        let keyboard = Keyboard(controller)
        controller.goToFile(nil)
        keyboard.type("c.ts")
        keyboard.enter()
        #expect(await waitUntil { !controller.finder.isOpen && shown(controller) == "c.ts" })
        // The tabs behind the field stay as they are.
        controller.openFile("b.ts", line: nil)
        controller.goToFile(nil)
        let next = NSMenuItem(title: "", action: #selector(ProjectWindowController.nextTab(_:)), keyEquivalent: "")
        #expect(!controller.validateMenuItem(next))
        controller.finder.close(restoringFocus: true)
        #expect(controller.validateMenuItem(next))
    }

    @Test func goToFileSaysWhenNothingMatchesAndEscapeGivesTheKeyboardBack() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await opened(fixture)
        let keyboard = Keyboard(controller)
        controller.code.focus()
        controller.goToFile(nil)
        keyboard.type("nothing-like-it")
        #expect(await waitUntil { controller.finder.status == "No matches" })
        keyboard.escape()
        #expect(!controller.finder.isOpen && controller.window?.firstResponder === controller.code.codeView)
        // ⌘W closes the field, not the file behind it.
        controller.goToFile(nil)
        controller.closeTab(nil)
        #expect(!controller.finder.isOpen && titles(controller).count == 1)
    }
}
