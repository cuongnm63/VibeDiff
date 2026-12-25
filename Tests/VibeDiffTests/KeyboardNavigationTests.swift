import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct KeyboardNavigationTests {
    private func open(_ fixture: WindowFixture, changing changes: [String: [Int]], lines: Int = 60) async -> (ProjectWindowController, Keyboard) {
        fixture.makeRepo(lines: lines, changing: changes)
        let controller = fixture.open(command: nil)
        _ = await waitUntil { controller.model.files.count == changes.count && controller.model.loaded != nil }
        return (controller, Keyboard(controller))
    }

    private func shown(_ controller: ProjectWindowController, _ path: String) async -> Bool {
        await waitUntil { controller.model.selection?.path == path && controller.code.isShowingCode && !controller.code.isPreparing }
    }

    /// The first row of every block of the rows on screen.
    private func starts(_ controller: ProjectWindowController) -> [Int] {
        let rows = controller.code.codeView.rows
        var result: [Int] = []
        var position = -1
        while let next = FileDiff.nextChange(in: rows, after: position) {
            result.append(next)
            position = next
        }
        return result
    }

    @Test func everyPaneHasItsNumber() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.write("package.json", #"{"scripts": {"dev": "x"}}"#)
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10]])
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        let window = controller.window
        keyboard.show(1)
        #expect(!controller.showsIssues && controller.strip.buttons[.issues]?.isHidden == true)
        controller.showIssues(nil)
        #expect(!controller.isOnIssues)
        controller.setLinear(.init(isShown: true))
        for (number, content) in [(1, SidebarViewController.Content.files), (2, .changes), (3, .reviews), (4, .issues)] {
            #expect(keyboard.press("\(number)", code: [1: 18, 2: 19, 3: 20, 4: 21][number]!, .command))
            #expect(controller.sidebar.shown == content && controller.strip.buttons[content]?.state == .on)
            #expect(controller.strip.buttons[content]?.toolTip?.contains("\u{2318}\(number)") == true)
        }
        // Those at the bottom have theirs with Option, and do what a click on them does.
        for (number, key, code, button) in [(1, "1", 18, controller.strip.scriptsButton), (2, "2", 19, controller.strip.gitButton), (3, "3", 20, controller.strip.terminalButton)] as [(Int, String, UInt16, NSButton)] {
            #expect(button.toolTip?.contains("\u{2325}\(number)") == true)
            let before = button.state
            #expect(keyboard.press(key, code: code, .option) && button.state != before)
            #expect(keyboard.press(key, code: code, .option) && button.state == before, "\(number)")
        }
        keyboard.show(5)
        #expect(controller.panel.isGitLogShown && controller.codeArea.isPanelShown)
        keyboard.show(4)
        #expect(controller.panel.isTerminalShown && controller.terminal.hasFocus)
        keyboard.show(7)
        #expect(window?.firstResponder === controller.code.codeView)
        keyboard.show(8)
        #expect(controller.rightPane.hasFocus)
    }

    @Test func optionDownVisitsEveryChangeThenTheNextFile() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10, 40], "b.txt": [20]])
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        #expect(controller.window?.firstResponder === controller.code.codeView)
        let view = controller.code.codeView
        let rows = starts(controller)
        #expect(rows.count == 2)

        keyboard.optionDown()
        #expect(view.markedChange?.lowerBound == rows[0])
        keyboard.optionDown()
        #expect(view.markedChange?.lowerBound == rows[1])
        keyboard.optionDown()
        #expect(await shown(controller, "b.txt"))
        #expect(view.markedChange?.lowerBound == starts(controller)[0])

        keyboard.optionUp()
        #expect(await shown(controller, "a.txt"))
        #expect(view.markedChange?.lowerBound == starts(controller).last)
    }

    @Test func endsOfTheListBeepAndStay() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20]])
        var beeps = 0
        controller.onBoundary = { beeps += 1 }
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)

        keyboard.optionDown()
        keyboard.optionUp()
        #expect(beeps == 1)
        #expect(controller.model.selection?.path == "a.txt")
        keyboard.previousFile()
        #expect(beeps == 2)

        keyboard.nextFile()
        #expect(await shown(controller, "b.txt"))
        keyboard.optionDown()
        keyboard.optionDown()
        #expect(beeps == 3)
        keyboard.nextFile()
        #expect(beeps == 4)
        #expect(controller.model.selection?.path == "b.txt")
        #expect(controller.code.codeView.markedChange != nil)
    }

    @Test func fileWithoutChangesToStepThroughIsOneStop() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.git(["init", "-q", "-b", "main"])
        fixture.write("a.txt", "one\ntwo\n")
        fixture.write("b.bin", "x\u{0}y\n")
        fixture.write("c.txt", "one\ntwo\n")
        fixture.git(["add", "-A"])
        fixture.git(["commit", "-q", "-m", "initial"])
        fixture.write("a.txt", "one\nchanged\n")
        fixture.write("b.bin", "x\u{0}z\n")
        fixture.write("c.txt", "changed\ntwo\n")
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)

        keyboard.optionDown()
        #expect(controller.code.codeView.markedChange != nil)
        keyboard.optionDown()
        #expect(await waitUntil { controller.model.selection?.path == "b.bin" && controller.code.message == "Binary file" })
        keyboard.optionDown()
        #expect(await shown(controller, "c.txt"))
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller)[0])
        keyboard.optionUp()
        #expect(await waitUntil { controller.model.selection?.path == "b.bin" && controller.code.message == "Binary file" })
        keyboard.optionUp()
        #expect(await shown(controller, "a.txt"))
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller).last)
    }

    @Test func fileAndPaneShortcutsWorkFromEveryPane() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30]])
        #expect(await shown(controller, "a.txt"))
        controller.showFiles(nil)
        #expect(await waitUntil { controller.sidebar.files.list.rows.count == 4 })
        let table = controller.sidebar.files.list.table
        let panes: [(Int, () -> Bool)] = [
            (1, { controller.window?.firstResponder === table }),
            (4, { controller.terminal.hasFocus }),
            (7, { controller.window?.firstResponder === controller.code.codeView }),
            (8, { controller.chat.hasFocus }),
        ]
        for (start, _) in panes {
            keyboard.show(start)
            for (pane, hasFocus) in panes {
                keyboard.show(pane)
                #expect(hasFocus())
                keyboard.show(start)
            }
            let before = controller.model.selection?.path
            keyboard.nextFile()
            #expect(await waitUntil { controller.model.selection?.path != before })
            keyboard.previousFile()
            #expect(await waitUntil { controller.model.selection?.path == before })
        }
        #expect(table.selectedRow >= 0)
    }

    @Test func showChangesAndShowTerminalOpenACollapsedPane() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10]])
        controller.split.changesItem.isCollapsed = true
        controller.split.sideItem.isCollapsed = true
        keyboard.show(1)
        #expect(!controller.split.changesItem.isCollapsed)
        #expect(controller.window?.firstResponder is NSTableView)
        keyboard.show(8)
        #expect(!controller.split.sideItem.isCollapsed && controller.chat.hasFocus)
        controller.toggleTerminal(nil)
        #expect(!controller.codeArea.isPanelShown)
        keyboard.show(4)
        #expect(controller.codeArea.isPanelShown && controller.terminal.hasFocus)
    }

    @Test func withNothingSelectedFileKeysPickTheEnds() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30]])
        #expect(await shown(controller, "a.txt"))
        controller.model.selection = nil
        keyboard.nextFile()
        #expect(controller.model.selection?.path == "a.txt")
        controller.model.selection = nil
        keyboard.previousFile()
        #expect(controller.model.selection?.path == "c.txt")
        controller.model.selection = nil
        keyboard.show(7)
        keyboard.optionUp()
        #expect(await shown(controller, "c.txt"))
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller).last)
        controller.model.selection = nil
        keyboard.optionDown()
        #expect(await shown(controller, "a.txt"))
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller)[0])
    }

    @Test func choosingAnotherFileForgetsTheWishToLandOnAChange() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30]])
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        keyboard.optionDown()
        keyboard.optionDown()
        controller.model.selection = controller.model.files[2]
        #expect(await shown(controller, "c.txt"))
        #expect(controller.code.codeView.markedChange == nil)
    }

    @Test func listFollowsTheSelectedFile() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        var changes: [String: [Int]] = [:]
        for index in 0..<60 { changes[String(format: "f%02d.txt", index)] = [5] }
        let (controller, keyboard) = await open(fixture, changing: changes)
        controller.window?.setContentSize(NSSize(width: 1200, height: 500))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let table = descendants(of: controller.changes.view, NSTableView.self)[0]
        #expect(await waitUntil { table.numberOfRows == 60 })
        keyboard.show(7)
        for _ in 0..<45 { keyboard.nextFile() }
        #expect(controller.model.selection?.path == "f45.txt")
        #expect(table.visibleRect.contains(table.rect(ofRow: table.selectedRow)))
        #expect(table.selectedRow == 45)
        for _ in 0..<40 { keyboard.previousFile() }
        #expect(table.visibleRect.contains(table.rect(ofRow: table.selectedRow)))
    }

    @Test func terminalGetsOptionArrowsUnchangedAndTheMenuDoesNot() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let output = fixture.folder.appendingPathComponent("typed.txt").path
        fixture.makeRepo(changing: ["a.txt": [10], "b.txt": [20]])
        let controller = fixture.open(command: "sh -c 'while IFS= read -r line; do printf \"%s\\n\" \"$line\" | cat -v >> \(output); done'")
        let keyboard = Keyboard(controller)
        #expect(await waitUntil { controller.model.files.count == 2 && controller.model.loaded != nil })
        #expect(await waitUntil { controller.hasRunningCommand })
        keyboard.show(4)
        #expect(controller.terminal.hasFocus)
        let selected = controller.model.selection?.path

        keyboard.optionDown()
        keyboard.press("\r", code: 36, [])
        let typed = { (try? String(contentsOfFile: output, encoding: .utf8)) ?? "" }
        #expect(await waitUntil { typed().contains("^[") })
        #expect(controller.model.selection?.path == selected)
        #expect(controller.code.codeView.markedChange == nil)

        // Outside the terminal the same key belongs to the menu.
        keyboard.show(7)
        keyboard.optionDown()
        #expect(controller.code.codeView.markedChange != nil)
    }

    @Test func navigateMenuSitsBetweenViewAndWindowWithTheShortcuts() {
        let menu = MainMenu.make(recent: NSMenu())
        let titles = menu.items.map { $0.submenu?.title ?? "" }
        #expect(titles == ["VibeDiff", "File", "Edit", "View", "Navigate", "Git", "Run", "Window", "Help"])
        let items = menu.items[4].submenu?.items ?? []
        let rows = items.map { item -> String in
            guard !item.isSeparatorItem else { return "-" }
            return "\(item.title)|\(item.keyEquivalent.unicodeScalars.map { String($0.value, radix: 16) }.joined())|\(item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask).rawValue)"
        }
        let option = NSEvent.ModifierFlags.option.rawValue
        let command = NSEvent.ModifierFlags.command.rawValue
        let shift = NSEvent.ModifierFlags.shift.rawValue
        #expect(rows == [
            "Next Change|f701|\(option)", "Previous Change|f700|\(option)",
            "Next File|5d|\(command)", "Previous File|5b|\(command)", "Back|f702|\(option | command)", "Forward|f703|\(option | command)", "-",
            "Show Files|31|\(command)", "Show Changes|32|\(command)", "Show Pull Requests|33|\(command)", "Show Issues|34|\(command)", "Scripts|31|\(option)", "Git Log|32|\(option)", "Terminal|33|\(option)", "Show Code|37|\(command)", "Show Chat|38|\(command)", "-",
            "Next Tab|7d|\(shift | command)", "Previous Tab|7b|\(shift | command)",
        ])
    }

    @Test func fileAndChangeItemsAreDisabledWithoutChanges() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        _ = Keyboard(controller)
        let items = NSApp.mainMenu?.items[4].submenu?.items.filter { !$0.isSeparatorItem } ?? []
        #expect(items.count == 17)
        #expect(items.prefix(6).allSatisfy { !controller.validateMenuItem($0) })
        // This folder shows no issues, has no scripts and no git log, and there is one chat.
        #expect(items.suffix(11).map { controller.validateMenuItem($0) } == [true, true, true, false, false, false, true, true, true, false, false])
    }

    @Test func failedLoadDoesNotKillTheChangeKeys() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20]])
        var beeps = 0
        controller.onBoundary = { beeps += 1 }
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        keyboard.optionDown()
        // Unreadable file: git lists it, loading its diff fails.
        let unreadable = fixture.folder.appendingPathComponent("b.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable) }
        keyboard.optionDown()
        #expect(await waitUntil { controller.model.selection?.path == "b.txt" && controller.model.selectionFailure != nil })
        keyboard.optionDown()
        #expect(beeps == 1)
    }

    @Test func wishSurvivesARefreshAndFollowsTheChangedFile() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30]])
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        keyboard.optionDown()
        keyboard.optionDown()
        #expect(controller.model.selection?.path == "b.txt")
        fixture.write("c.txt", (0..<60).map { ($0 == 31 ? "other" : "line \($0)") + "\n" }.joined())
        fixture.write("b.txt", (0..<60).map { ($0 == 5 || $0 == 45 ? "again \($0)" : "line \($0)") + "\n" }.joined())
        #expect(await waitUntil(15) { controller.model.selection?.path == "b.txt" && controller.code.codeView.markedChange != nil })
        #expect(await waitUntil { !controller.code.isPreparing })
        let rows = starts(controller)
        #expect(controller.code.codeView.markedChange?.lowerBound == rows[0])
        #expect(controller.model.selection?.path == "b.txt")
        keyboard.optionDown()
        #expect(controller.code.codeView.markedChange?.lowerBound == rows[1])
    }

    @Test func targetThatDisappearsBeforeItLoadsLeavesTheKeysAlive() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30]])
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        keyboard.optionDown()
        keyboard.optionDown()
        fixture.git(["checkout", "--", "b.txt"])
        #expect(await waitUntil { controller.model.files.count == 2 && !controller.code.isPreparing })
        keyboard.optionDown()
        #expect(await waitUntil { controller.code.codeView.markedChange != nil })
        #expect(controller.model.selection?.path != "b.txt")
        #expect(controller.model.selection != nil)
    }

    @Test func twoQuickPressesAtTheEndOfAFileLandInTheNextFileOnly() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30]])
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        keyboard.optionDown()
        keyboard.optionDown()
        keyboard.optionDown()
        keyboard.optionDown()
        #expect(await shown(controller, "b.txt"))
        await pump(0.3)
        #expect(controller.model.selection?.path == "b.txt")
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller)[0])
    }

    @Test func capsLockDoesNotLetTheMenuTakeOptionArrowsFromTheTerminal() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10]])
        #expect(await shown(controller, "a.txt"))
        keyboard.show(4)
        keyboard.press(Keyboard.down, code: 125, [.option, .capsLock])
        #expect(controller.code.codeView.markedChange == nil)
    }

    private func unreadable(_ fixture: WindowFixture, _ path: String) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.folder.appendingPathComponent(path).path)
    }

    @Test func failureOfOneFileDoesNotSpoilTheKeysForTheNext() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture, changing: ["a.txt": [10], "b.txt": [20], "c.txt": [30], "d.txt": [40]])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.folder.appendingPathComponent("b.txt").path) }
        #expect(await shown(controller, "a.txt"))
        keyboard.show(7)
        keyboard.optionDown()
        try unreadable(fixture, "b.txt")
        keyboard.optionDown()
        #expect(await waitUntil { controller.model.selection?.path == "b.txt" && controller.model.displayedError != nil })
        let message = controller.model.displayedError ?? ""
        let table = descendants(of: controller.changes.view, NSTextField.self)
        #expect(table.contains { $0.stringValue == message && !$0.isHidden })

        // Two quick presses: the first opens c, the second must wait for it and not skip it.
        keyboard.optionDown()
        keyboard.optionDown()
        #expect(await shown(controller, "c.txt"))
        await pump(0.3)
        #expect(controller.model.selection?.path == "c.txt")
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller)[0])
        #expect(!descendants(of: controller.changes.view, NSTextField.self).contains { $0.stringValue == message && !$0.isHidden })

        keyboard.optionUp()
        #expect(await waitUntil { controller.model.selection?.path == "b.txt" && controller.model.selectionFailure != nil })
        keyboard.optionUp()
        #expect(await shown(controller, "a.txt"))
        #expect(controller.code.codeView.markedChange?.lowerBound == starts(controller).last)
    }

    private func descendants<T: NSView>(of view: NSView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(of: $0, type) }
    }
}
