import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct GitLogTests {
    /// First, Second (changes a.ts line 2, adds b.ts), then a.ts is changed on disk with a new line at the top.
    private func opened() async -> (WindowFixture, ProjectWindowController) {
        let fixture = WindowFixture()
        fixture.write("a.ts", "one\ntwo\nthree\nfour\nfive\nsix\n")
        fixture.git(["init", "-q", "-b", "main"])
        fixture.git(["add", "-A"])
        fixture.git(["commit", "-q", "-m", "First"])
        fixture.git(["branch", "old"])
        fixture.write("a.ts", "one\nTWO\nthree\nfour\nfive\nsix\n")
        fixture.write("b.ts", "b\n")
        fixture.git(["add", "-A"])
        fixture.git(["commit", "-q", "-m", "Second\n\nIt shouts."])
        fixture.write("a.ts", "zero\none\nTWO\nthree\nfour\nfive\nsix\n")
        let controller = fixture.open(command: nil)
        controller.model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null"] }
        #expect(await waitUntil { controller.model.files.count == 1 && controller.code.isShowingCode && !controller.code.isPreparing && controller.model.head != nil })
        return (fixture, controller)
    }

    private func log(_ controller: ProjectWindowController) -> GitLogViewController? { controller.panel.shown as? GitLogViewController }

    @Test func theIconShowsTheCommitsAndWhatTheyChanged() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        controller.openFile("a.ts", line: nil)
        click(controller.strip.gitButton)
        let log = try #require(log(controller))
        #expect(controller.codeArea.isPanelShown && controller.strip.gitButton.state == .on)
        #expect(await waitUntil { log.commits.map(\.subject) == ["Second", "First"] })
        #expect(log.branchList.rows.map(\.name) == ["All Branches", "Local", "main", "old"])
        log.table.selectRowIndexes([0], byExtendingSelection: false)
        #expect(await waitUntil { log.fileList.rows.map(\.name) == ["a.ts", "b.ts"] && log.message == "Second\n\nIt shouts." })

        // A file of the commit opens in the window of that commit, and the next one in the same.
        log.fileList.onOpen(log.fileList.rows[1])
        let panel = try #require(controller.commitPanel), popup = try #require(panel.contentViewController as? FilesPopup)
        #expect(await waitUntil { popup.preview.code.headerPath.hasPrefix("b.ts") && popup.list.selectedRow?.id == "b.ts" })
        log.fileList.onOpen(log.fileList.rows[0])
        #expect(await waitUntil { popup.preview.code.headerPath.hasPrefix("a.ts") && popup.preview.code.codeView.diff?.hunks == [Hunk(old: 1..<2, new: 1..<2)] })
        #expect(controller.commitPanel === panel && controller.fileTabs.tabs.count == 1 && controller.model.selection?.revision == nil)
        panel.close()

        // A version of the past can also be in a tab.
        controller.model.selection = popup.files[0]
        let commit = log.commits[0].shortID
        #expect(await waitUntil { controller.code.headerPath == "a.ts @ \(commit)" && controller.code.codeView.diff?.new.count == 6 })
        #expect(controller.code.codeView.diff?.hunks == [Hunk(old: 1..<2, new: 1..<2)])
        #expect(controller.fileTabs.bar.tabs.map(\.item.title) == ["a.ts", "a.ts @ \(commit)"] && controller.changes.list.selectedRow == nil)
        // What happens on disk does not touch it.
        fixture.write("a.ts", "other\n")
        fixture.write("c.ts", "c\n")
        #expect(await waitUntil { controller.model.unversioned.count == 1 })
        #expect(controller.code.codeView.diff?.new.count == 6 && controller.model.selection?.revision != nil)
        controller.openFile("a.ts", line: nil)
        #expect(await waitUntil { controller.code.headerPath == "a.ts" && controller.code.codeView.diff?.new.count == 1 })

        click(controller.strip.gitButton)
        #expect(!controller.codeArea.isPanelShown && controller.strip.gitButton.state == .off)
    }

    @Test func aDoubleClickShowsTheCommit() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        controller.showGitLog()
        let log = try #require(log(controller))
        #expect(await waitUntil { log.commits.count == 2 })
        #expect(log.table.doubleAction != nil && log.table.target === log)
        let shown = controller.model.selection?.id
        log.onOpenCommit(log.commits[0])
        let panel = try #require(controller.commitPanel), popup = try #require(panel.contentViewController as? FilesPopup)
        #expect(panel.title == "Second  \u{00B7}  \(log.commits[0].shortID)" && popup.modes.window === panel)
        #expect(await waitUntil { popup.files.map(\.path) == ["a.ts", "b.ts"] && popup.preview.code.codeView.diff?.hunks == [Hunk(old: 1..<2, new: 1..<2)] })
        popup.list.onOpen(popup.list.rows[1])
        #expect(await waitUntil { popup.preview.code.headerPath.hasPrefix("b.ts") && popup.preview.code.codeView.diff?.new.count == 1 })
        #expect(controller.model.selection?.id == shown)
        // The first commit has no parent.
        log.onOpenCommit(log.commits[1])
        let first = try #require(controller.commitPanel?.contentViewController as? FilesPopup)
        #expect(await waitUntil { first.files.map(\.path) == ["a.ts"] && first.preview.code.codeView.diff?.new.count == 6 })
        controller.commitPanel?.close()
        #expect(controller.commitPanel == nil)
    }

    @Test func branchesAreInFolders() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        for name in ["feature/cart/total", "feature/login", "fix/price"] { fixture.git(["branch", name]) }
        fixture.git(["update-ref", "refs/remotes/origin/feature/pay", "HEAD"])
        fixture.git(["checkout", "-q", "fix/price"])
        controller.showGitLog()
        let log = try #require(log(controller)), list = log.branchList
        func names() -> [String] { list.rows.map { String(repeating: " ", count: $0.depth) + $0.name } }
        let local = ["All Branches", "Local", " feature", " fix", "  price", " main", " old", "Remote", " origin", "  feature"]
        // The folder of the current branch is open.
        #expect(await waitUntil { names() == local })
        #expect(list.rows[4].symbol == "checkmark" && list.rows[2].trailing == "2")
        list.onToggle(list.rows[2].id)
        #expect(Array(names()[2...5]) == [" feature", "  cart", "  login", " fix"])
        list.onToggle(list.rows[3].id)
        #expect(names()[4] == "   total" && list.rows[4].toolTip == "feature/cart/total")
        list.onOpen(list.rows[4])
        #expect(await waitUntil { log.commits.map(\.subject) == ["Second", "First"] } && log.chosenBranch == "refs/heads/feature/cart/total")
        // It stays as it was left, also after another branch is checked out.
        fixture.git(["checkout", "-q", "feature/login"])
        #expect(await waitUntil { list.rows.first { $0.name == "login" }?.symbol == "checkmark" })
        #expect(names().contains("   total") && !names().contains("  price"))
        list.onToggle("Local/feature/")
        #expect(!names().contains("  login"))
    }

    @Test func theFiltersAreNextToTheField() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        fixture.git(["checkout", "-q", "--", "a.ts"])
        fixture.git(["checkout", "-q", "-b", "feature/pay", "old"])
        fixture.git(["-c", "user.name=Ann [bot]", "commit", "-q", "--allow-empty", "-m", "By Ann"])
        fixture.git(["checkout", "-q", "main"])
        controller.showGitLog()
        let log = try #require(log(controller))
        #expect(await waitUntil { log.commits.count == 3 })
        #expect(log.branchFilter.name == "Branch" && log.authorFilter.name == "Author" && log.branchFilter.frame.minX >= log.field.frame.maxX && log.authorFilter.frame.minX >= log.branchFilter.frame.maxX)
        func open(_ button: HeaderButton) throws -> FilterListView {
            button.sendAction(button.action, to: button.target)
            return try #require(log.dropdown?.isVisible == true ? log.dropdown?.list : nil)
        }
        func choose(_ title: String, in button: HeaderButton) throws {
            let list = try open(button)
            list.onChoose(try #require(list.shown.first { $0.title == title }))
            #expect(log.dropdown?.isVisible == false && !button.isOpen)
        }
        // The authors are read a moment later than the commits.
        #expect(await waitUntil { log.authors.count == 2 })
        #expect(try open(log.authorFilter).shown.map(\.title) == ["All Authors", "Ann [bot]", "Test User"])
        log.dropdown?.close()
        try choose("Ann [bot]", in: log.authorFilter)
        #expect(await waitUntil { log.commits.map(\.subject) == ["By Ann"] } && log.authorFilter.name == "Ann [bot]")
        try choose("Test User", in: log.authorFilter)
        #expect(await waitUntil { log.commits.map(\.subject) == ["Second", "First"] })

        // Branches are in folders, and typing finds one in a closed folder. Both filters count together, and the list at the left follows.
        let list = try open(log.branchFilter)
        #expect(list.shown.map(\.title) == ["All Branches", "Local", "feature", "main", "old"] && list.shown[0].isCurrent && !list.shown[3].isCurrent)
        type(list, "pay")
        #expect(list.shown.map(\.title) == ["feature/pay"])
        list.onChoose(list.shown[0])
        #expect(await waitUntil { log.commits.map(\.subject) == ["First"] } && log.branchFilter.name == "feature/pay" && log.chosenAuthor == "Test User")
        log.branchList.onOpen(try #require(log.branchList.rows.first { $0.name == "main" }))
        #expect(await waitUntil { log.commits.map(\.subject) == ["Second", "First"] } && log.branchFilter.name == "main")
        try choose("All Branches", in: log.branchFilter)
        #expect(log.branchList.selectedRow?.name == "All Branches")
        try choose("All Authors", in: log.authorFilter)
        #expect(await waitUntil { log.commits.count == 3 })
        // A second click on the button only closes the list.
        _ = try open(log.branchFilter)
        log.branchFilter.sendAction(log.branchFilter.action, to: log.branchFilter.target)
        #expect(log.dropdown?.isVisible == false)
    }

    @Test func aBranchAndATextNarrowTheList() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        controller.showGitLog()
        let log = try #require(log(controller))
        #expect(await waitUntil { log.commits.count == 2 })
        log.branchList.onOpen(try #require(log.branchList.rows.first { $0.name == "old" }))
        #expect(await waitUntil { log.commits.map(\.subject) == ["First"] })
        log.branchList.onOpen(log.branchList.rows[0])
        #expect(await waitUntil { log.commits.count == 2 })
        log.field.onChange("shouts")
        #expect(await waitUntil { log.commits.map(\.subject) == ["Second"] })
        log.field.onChange("nothing like it")
        #expect(await waitUntil { log.commits.isEmpty && log.status == "No commit matches" })
        log.field.onChange("")
        #expect(await waitUntil { log.commits.count == 2 && log.status.isEmpty })
        // A new commit comes by itself.
        fixture.git(["commit", "-q", "-a", "-m", "Third"])
        #expect(await waitUntil { log.commits.first?.subject == "Third" })
    }

    @Test func checksOutARevision() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        fixture.git(["checkout", "-q", "--", "a.ts"])
        controller.showGitLog()
        let log = try #require(log(controller))
        #expect(await waitUntil { log.commits.count == 2 && controller.model.files.isEmpty })
        let first = log.commits[1], menu = try #require(log.onCommitMenu(first))
        #expect(menu.items.map(\.title) == ["Show Changes", "", "Check Out \(first.shortID)\u{2026}", "New Branch from \(first.shortID)\u{2026}", "New Tag\u{2026}", "", "Cherry-Pick", "Revert Commit", "Reset Branch to Here\u{2026}", "",
                                             "Edit Message\u{2026}", "Squash into Previous\u{2026}", "Drop Commit\u{2026}", "", "Copy Commit Number"])
        (menu.items[2].representedObject as? MenuAction)?.choose(nil)
        // Nothing happens without the answer.
        #expect(await waitUntil { controller.window?.attachedSheet != nil })
        #expect(controller.model.head == .branch("main"))
        controller.window?.endSheet(controller.window!.attachedSheet!, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { if case .detached(let commit)? = controller.model.head { first.id.hasPrefix(commit) } else { false } })
        #expect(try String(contentsOf: fixture.folder.appendingPathComponent("a.ts"), encoding: .utf8).hasPrefix("one\ntwo"))
    }

    @Test func aClickSaysWhoWroteTheLine() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        let view = controller.code.codeView
        func press(_ line: Int) {
            let row = view.rows.firstIndex { $0.newLine == line }!
            let point = view.convert(NSPoint(x: view.textOrigin + 2, y: view.top(ofRow: row) + view.lineHeight / 2), to: nil)
            for (type, act) in [(NSEvent.EventType.leftMouseDown, view.mouseDown), (.leftMouseUp, view.mouseUp)] {
                act(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
        }
        press(2)
        #expect(await waitUntil { view.lineNote?.toolTip.hasPrefix("Second") == true })
        #expect(view.lineNote?.text.hasPrefix("Test User, ") == true && view.clickedLine?.key.line == 2)
        press(0)
        #expect(await waitUntil { view.lineNote?.text == "Not committed yet" })
        press(1)
        #expect(await waitUntil { view.lineNote?.toolTip.hasPrefix("First") == true })

        // The note leads to the commit.
        let area = try #require(view.rows.firstIndex { $0.newLine == 1 }.flatMap { view.note($0, in: view.columns[0])?.area })
        let id = try #require(view.lineNote?.commit)
        #expect(view.spot(at: NSPoint(x: area.midX, y: area.midY)) == .commit(id))
        view.onShowCommit?(id)
        #expect(await waitUntil { log(controller)?.selectedCommit?.id == id })
    }

    @Test func theMenuShowsTheHistoryOfTheFileAndTheSelection() async throws {
        let (fixture, controller) = await opened()
        defer { fixture.tearDown() }
        let view = controller.code.codeView
        func choose(_ title: String) throws {
            let item = try #require(view.onMenu?()?.items.first { $0.title == title })
            #expect(item.isEnabled)
            (item.representedObject as? MenuAction)?.choose(nil)
        }
        #expect(view.onMenu?()?.items.first { $0.title == "Show History for Selection" }?.isEnabled == false)
        let open = controller.model.selection
        var popup: HistoryPopup? { controller.historyPanel?.contentViewController as? HistoryPopup }
        try choose("Show Git History")
        #expect(await waitUntil { popup?.log.commits.map(\.subject) == ["Second", "First"] })
        #expect(controller.historyPanel?.title == "History: a.ts" && controller.panel.histories.isEmpty)
        // Its latest change is shown at once, in the same window; the open file stays.
        #expect(await waitUntil { popup?.preview.file?.revision?.commit == popup?.log.commits[0].id && popup?.preview.code.codeView.rows.contains { $0.isChange } == true })
        #expect(controller.model.selection == open)

        controller.openFile("a.ts", line: nil)
        #expect(await waitUntil { controller.code.headerPath == "a.ts" && !controller.code.isPreparing && view.rows.count >= 4 })
        func select(_ line: Int) {
            let row = view.rows.firstIndex { $0.newLine == line }!
            view.setSelection(from: TextPosition(row: row, utf16Offset: 0), to: TextPosition(row: row, utf16Offset: 3))
        }
        // "three" was only written once, and stands one line lower on disk.
        select(3)
        try choose("Show History for Selection")
        #expect(await waitUntil { controller.historyPanel?.title == "History: a.ts:4" && popup?.log.commits.map(\.subject) == ["First"] })
        controller.historyPanel?.cancelOperation(nil)
        #expect(controller.historyPanel == nil)
        controller.openFile("a.ts", line: nil)
        #expect(await waitUntil { controller.code.headerPath == "a.ts" && !controller.code.isPreparing && view.rows.count >= 4 })
        select(0)
        try choose("Show History for Selection")
        #expect(await waitUntil { controller.window?.attachedSheet != nil })
    }

    @Test(arguments: [300, 560, 650, 900]) func theSubjectNeverRunsIntoTheAuthor(width: Int) throws {
        func picture(_ subject: String) throws -> NSBitmapImageRep {
            let names = ["origin/feature/opening-hours", "feature/opening-hours"].map { CommitReference(kind: $0.hasPrefix("origin") ? .remote : .branch, name: $0) }
            let cell = CommitCell()
            cell.frame = NSRect(x: 0, y: 0, width: width, height: 26)
            cell.show(Commit(id: "a", parents: [], author: "Linh", date: Date(timeIntervalSince1970: 0), references: names, subject: subject, file: nil), lanes: nil)
            let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: rep)
            return rep
        }
        let short = try picture(""), long = try picture(String(repeating: "Opening hours ", count: 30))
        let scale = short.pixelsWide / width, end = width - (width > 500 ? 295 : 76) - 8
        func differ(_ columns: Range<Int>) -> Bool {
            columns.contains { x in (0..<short.pixelsHigh).contains { short.colorAt(x: x, y: $0) != long.colorAt(x: x, y: $0) } }
        }
        #expect(!differ(end * scale..<short.pixelsWide))
        // And there is something of it to read.
        #expect(differ((end - 100) * scale..<end * scale))
    }
}
