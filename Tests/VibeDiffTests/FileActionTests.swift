import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct FileActionTests {
    private func opened() async -> (WindowFixture, ProjectWindowController, bin: URL) {
        let fixture = WindowFixture(), bin = fixture.folder.appendingPathComponent(".git/bin")
        fixture.showsUnversioned = true
        fixture.makeRepo(changing: ["src/deep/a.ts": [1], "src/b.ts": [2], "c.ts": [3]])
        fixture.write(".idea/workspace.xml", "<a/>\n")
        fixture.write(".vscode/settings.json", "{}\n")
        let controller = fixture.open(command: nil)
        controller.model.moveToTrash = { item in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: bin.appendingPathComponent(UUID().uuidString))
        }
        #expect(await waitUntil { controller.model.files.count == 3 })
        return (fixture, controller, bin)
    }

    private func binned(_ bin: URL) -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: bin.path)) ?? []).count }
    private func sheet(_ controller: ProjectWindowController) -> RevertViewController? { controller.window?.attachedSheet?.contentViewController as? RevertViewController }

    private func select(_ ids: [String], in list: TreeListView) {
        list.table.selectRowIndexes(IndexSet(list.rows.indices.filter { ids.contains(list.rows[$0].id) }), byExtendingSelection: false)
    }

    @Test func commandOneShowsWhereTheOpenFileIs() async {
        let (fixture, controller, _) = await opened()
        defer { fixture.tearDown() }
        let files = controller.sidebar.files
        controller.openFile("src/deep/a.ts", line: nil)
        #expect(Keyboard(controller).press("1", code: 18, .command))
        #expect(await waitUntil { files.list.selectedRow?.id == "src/deep/a.ts" })
        #expect(controller.sidebar.shown == .files && files.list.rows.map(\.id) == ["/", "src/", "src/deep/", "src/deep/a.ts", "src/b.ts", "c.ts"])
        // Closed again and asked again, for another file too.
        files.list.onToggle("src/")
        controller.openFile("src/b.ts", line: nil)
        controller.showFiles(nil)
        #expect(await waitUntil { files.list.selectedRows.map(\.id) == ["src/b.ts"] })
    }

    @Test func aFileOpensOnlyWhenAskedTo() async {
        let (fixture, controller, _) = await opened()
        defer { fixture.tearDown() }
        let list = controller.sidebar.files.list
        controller.openFile("c.ts", line: nil)
        controller.showFiles(nil)
        #expect(await waitUntil { list.selectedRow?.id == "c.ts" })
        list.onToggle("src/")
        select(["src/b.ts", "c.ts"], in: list)
        #expect(controller.model.selection?.path == "c.ts" && list.selectedRows.count == 2)
        // An update leaves the selection alone.
        fixture.write("src/b.ts", "other\n")
        await pump(0.8)
        #expect(list.selectedRows.map(\.id) == ["src/b.ts", "c.ts"])
        #expect(list.opensOnDoubleClick && list.table.doubleAction != nil)
        list.onOpen(list.rows.first { $0.id == "src/b.ts" }!)
        #expect(controller.model.selection?.path == "src/b.ts" && controller.window?.firstResponder === controller.code.codeView)
    }

    @Test func oneFileShowsItsChangesAndGoesBack() async throws {
        let (fixture, controller, bin) = await opened()
        defer { fixture.tearDown() }
        controller.openFile("c.ts", line: nil)
        controller.showChanges(nil)
        #expect(await waitUntil { controller.changes.list.selectedRow?.id == "c.ts" })
        #expect(Keyboard(controller).press("r", code: 15, .command))
        #expect(await waitUntil { sheet(controller) != nil })
        let content = try #require(sheet(controller)), view = try #require(content.preview?.code.codeView)
        #expect(content.files.map(\.path) == ["c.ts"] && content.revertButton.isEnabled)
        #expect(await waitUntil { view.rows.contains { $0.isChange } })
        // Cancelled, nothing happens.
        content.onDone(nil)
        #expect(await waitUntil { controller.window?.attachedSheet == nil } && binned(bin) == 0)
        controller.revertFile(nil)
        #expect(await waitUntil { sheet(controller) != nil })
        sheet(controller)?.revertButton.performClick(nil)
        #expect(await waitUntil { !controller.model.files.contains { $0.path == "c.ts" } && controller.model.files.count == 2 })
        #expect(binned(bin) == 1)
    }

    @Test func severalFilesAreChosenFromAList() async throws {
        let (fixture, controller, bin) = await opened()
        defer { fixture.tearDown() }
        controller.openFile("c.ts", line: nil)
        controller.showChanges(nil)
        #expect(await waitUntil { controller.changes.list.selectedRow?.id == "c.ts" })
        #expect(Keyboard(controller).press("R", code: 15, [.command, .shift]))
        #expect(await waitUntil { sheet(controller) != nil })
        let content = try #require(sheet(controller))
        #expect(content.files.count == 3 && content.chosen.map(\.path) == ["c.ts"])
        content.list.onCheck("src/b.ts")
        #expect(content.chosen.count == 2 && content.revertButton.title == "Revert 2 Files")
        // A click shows the changes in a window of their own; another click there too.
        for path in ["src/b.ts", "src/deep/a.ts"] {
            content.list.onOpen(try #require(content.list.rows.first { $0.id == path }))
            let panel = try #require(controller.window?.attachedSheet?.childWindows?.first as? PopupPanel)
            let code = try #require(panel.contentViewController as? CodeViewController)
            #expect(panel.title == "Changes: \(path)")
            #expect(await waitUntil { code.headerPath == path && code.codeView.rows.contains { $0.isChange } })
        }
        content.revertButton.performClick(nil)
        #expect(await waitUntil { controller.model.files.map(\.path).sorted() == ["src/deep/a.ts"] })
        #expect(binned(bin) == 1 && controller.window?.attachedSheet == nil)
    }

    /// Return, sent to the sheet as the keyboard does.
    private func pressReturn(_ window: NSWindow) {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
    }

    @Test func returnConfirmsWhatTheTrashKeeps() async throws {
        let (fixture, controller, bin) = await opened()
        defer { fixture.tearDown() }
        let window = try #require(controller.window)
        // The changes of one file.
        controller.openFile("c.ts", line: nil)
        controller.split.changesItem.isCollapsed = true
        controller.revertFile(nil)
        #expect(await waitUntil { sheet(controller) != nil })
        pressReturn(try #require(window.attachedSheet))
        #expect(await waitUntil { window.attachedSheet == nil && controller.model.files.count == 2 } && binned(bin) == 1)
        // A list, which has the keyboard itself.
        controller.revertFiles(nil)
        #expect(await waitUntil { sheet(controller) != nil })
        let content = try #require(sheet(controller))
        pressReturn(try #require(window.attachedSheet))
        #expect(content.chosen.isEmpty && window.attachedSheet != nil)
        content.list.onCheck("src/b.ts")
        pressReturn(try #require(window.attachedSheet))
        #expect(await waitUntil { window.attachedSheet == nil && controller.model.files.map(\.path) == ["src/deep/a.ts"] })

        // What a force push or an abort loses is gone for good, so these want a click.
        for (button, isFinal) in [("Delete", false), ("Force Push", true), ("Push", false)] {
            var answers = 0
            controller.ask("Sure?", "", button: button, isDestructive: button != "Push", isFinal: isFinal) { _ in answers += 1 }
            #expect(await waitUntil { window.attachedSheet != nil })
            await pump(0.5)
            pressReturn(try #require(window.attachedSheet))
            if isFinal {
                await pump(1)
                #expect(answers == 0 && window.attachedSheet != nil, "\(button)")
                window.endSheet(try #require(window.attachedSheet), returnCode: .alertSecondButtonReturn)
            }
            #expect(await waitUntil(10) { window.attachedSheet == nil }, "\(button)")
            #expect(answers == (isFinal ? 0 : 1), "\(button)")
            if let left = window.attachedSheet { window.endSheet(left, returnCode: .alertSecondButtonReturn) }
        }
    }

    @Test func theSelectionAtTheLeftComesBeforeTheOpenFile() async throws {
        let (fixture, controller, _) = await opened()
        defer { fixture.tearDown() }
        controller.openFile("c.ts", line: nil)
        controller.showFiles(nil)
        #expect(await waitUntil { controller.sidebar.files.list.selectedRow?.id == "c.ts" })
        select(["src/"], in: controller.sidebar.files.list)
        controller.revertFile(nil)
        #expect(await waitUntil { sheet(controller) != nil })
        #expect(sheet(controller)?.chosen.map(\.path).sorted() == ["src/b.ts", "src/deep/a.ts"])
        sheet(controller)?.onDone(nil)
        // Without a list at the left it is the open file.
        controller.split.changesItem.isCollapsed = true
        controller.revertFile(nil)
        #expect(await waitUntil { sheet(controller) != nil })
        #expect(sheet(controller)?.files.map(\.path) == ["c.ts"])
        sheet(controller)?.onDone(nil)
    }

    @Test func pathsAndFinder() async throws {
        let (fixture, controller, _) = await opened()
        defer { fixture.tearDown() }
        let root = try #require(controller.model.root).path, keyboard = Keyboard(controller)
        controller.openFile("c.ts", line: nil)
        #expect(keyboard.press("C", code: 8, [.command, .shift]))
        #expect(NSPasteboard.general.string(forType: .string) == root + "/c.ts")
        // In a list it is what is selected there.
        controller.showFiles(nil)
        #expect(await waitUntil { !controller.sidebar.files.list.rows.isEmpty })
        select(["src/", "c.ts"], in: controller.sidebar.files.list)
        keyboard.press("C", code: 8, [.command, .shift])
        #expect(NSPasteboard.general.string(forType: .string) == root + "/src\n" + root + "/c.ts")
        var shown: [URL] = []
        controller.revealInFinder = { shown = $0 }
        let list = controller.sidebar.files.list, menu = try #require(controller.fileMenu(for: list.rows.filter { $0.id == "c.ts" }))
        func choose(_ title: String) { (menu.items.first { $0.title == title }?.representedObject as? MenuAction)?.choose(nil) }
        choose("Show in Finder")
        #expect(shown.map(\.path) == [root + "/c.ts"])
        choose("Copy Relative Path")
        #expect(NSPasteboard.general.string(forType: .string) == "c.ts")
    }

    @Test func theMenuAddsAndDeletes() async throws {
        let (fixture, controller, bin) = await opened()
        defer { fixture.tearDown() }
        fixture.write("src/new.ts", "new\n")
        let list = controller.sidebar.files.list
        controller.showFiles(nil)
        #expect(await waitUntil { !list.rows.isEmpty && controller.model.files.contains { $0.path == "src/new.ts" && $0.isUntracked } })
        // Open already, around the first changed file.
        #expect(await waitUntil { list.rows.contains { $0.id == "src/new.ts" } })
        func choose(_ title: String, _ id: String) throws {
            let item = try #require(list.rows.first { $0.id == id }.flatMap { list.onMenu($0) }?.items.first { $0.title == title })
            #expect(item.isEnabled)
            (item.representedObject as? MenuAction)?.choose(nil)
        }
        try choose("Git Add", "src/new.ts")
        #expect(await waitUntil { controller.model.files.contains { $0.path == "src/new.ts" && !$0.isUntracked } })

        select(["src/new.ts", "c.ts"], in: list)
        list.onDelete?(list.selectedRows)
        let window = try #require(controller.window)
        #expect(await waitUntil { window.attachedSheet != nil } && binned(bin) == 0)
        window.endSheet(window.attachedSheet!, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { binned(bin) == 2 && !list.rows.contains { ["src/new.ts", "c.ts"].contains($0.id) } })
    }

    @Test func theProjectIsTheTopFolderAndCannotBeDeleted() async throws {
        let (fixture, controller, bin) = await opened()
        defer { fixture.tearDown() }
        let files = controller.sidebar.files, list = files.list
        controller.showSidebar(.files)
        #expect(await waitUntil { list.rows.first?.id == TreeRow.rootID && list.rows.count > 1 })
        list.onToggle(TreeRow.rootID)
        #expect(list.rows.map(\.id) == ["/"])
        let menu = try #require(controller.fileMenu(for: list.rows))
        #expect(menu.items.first { $0.title == "Delete\u{2026}" }?.isEnabled == false && menu.items.first { $0.title == "Git Add" }?.isEnabled == true)
        select(["/"], in: list)
        list.onDelete?(list.selectedRows)
        try controller.model.delete([""])
        await pump(0.2)
        #expect(controller.window?.attachedSheet == nil && binned(bin) == 0)
        #expect(ProjectWindowController.changed(controller.model.allChanges, in: ["/"]).count == 3)
        // Finding a file opens it again.
        files.reveal("src/b.ts")
        #expect(list.selectedRow?.id == "src/b.ts")
    }

    @Test func filesAreCopiedAndPasted() async throws {
        let (fixture, controller, _) = await opened()
        defer { fixture.tearDown() }
        let list = controller.sidebar.files.list
        controller.showFiles(nil)
        #expect(await waitUntil { list.rows.contains { $0.id == "src/" } })
        func isThere(_ path: String) -> Bool { FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent(path).path) }
        select(["c.ts"], in: list)
        list.table.copy(nil)
        select(["src/"], in: list)
        #expect(list.table.canPaste())
        list.table.paste(nil)
        #expect(await waitUntil { isThere("src/c.ts") && list.selectedRow?.id == "src/c.ts" })
        // Beside itself it gets another name.
        select(["src/c.ts"], in: list)
        list.table.paste(nil)
        #expect(await waitUntil { list.selectedRow?.id == "src/c copy.ts" })
        // A folder that is still selected goes beside itself, not inside.
        select(["src/"], in: list)
        list.table.copy(nil)
        list.table.paste(nil)
        #expect(await waitUntil { list.selectedRow?.id == "src copy/" && isThere("src copy/deep/a.ts") })
        // Cut, it moves with its tab, and git sees a new name.
        controller.model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"] }
        controller.openFile("c.ts", line: nil)
        select(["c.ts"], in: list)
        list.table.cut(nil)
        #expect(isThere("c.ts"))
        select(["src/deep/"], in: list)
        list.table.paste(nil)
        #expect(await waitUntil { isThere("src/deep/c.ts") && !isThere("c.ts") && controller.fileTabs.shown?.path == "src/deep/c.ts" })
        #expect(await waitUntil { controller.model.files.contains { $0.path == "src/deep/c.ts" && $0.oldPath == "c.ts" } })
        #expect(!list.table.canPaste())
        // Text is no file.
        ProjectWindowController.copy("text")
        #expect(!list.table.canPaste())
    }
}

@Suite @MainActor
struct FoundAccountTests {
    @Test func takesOverTheFoldersOfTheTerminal() throws {
        let home = try TemporaryFolder(), storage = MemoryStorage(), manager = FileManager.default
        func folder(_ name: String) throws -> URL {
            let url = home.url.appendingPathComponent(name)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        for name in [".claude", ".claude-side-job", ".claude-work"] { try Data("{}".utf8).write(to: try folder(name).appendingPathComponent(".claude.json")) }
        // Never used as a config folder.
        _ = try folder(".claude-notes")
        let accounts = ClaudeAccounts(storage: storage)
        accounts.home = home.url.path
        accounts.find()
        accounts.find()
        #expect(accounts.all.map(\.name) == ["Main", "Side Job", "Work"] && accounts.all.map(\.folder) == [".claude", ".claude-side-job", ".claude-work"].map { home.url.path + "/" + $0 })
        // A removed one stays away, until it is added by hand.
        let work = accounts.all[2]
        accounts.remove(work)
        accounts.find()
        #expect(accounts.all.map(\.name) == ["Main", "Side Job"])
        #expect(accounts.add("Work").folder == work.folder)

        // A project gets the account it has conversations with.
        let project = try folder("project"), path = project.path
        let sessions = try folder(".claude-work/projects/" + TranscriptHistory.folderName(for: TranscriptHistory.pathOnDisk(project)!))
        let line = #"{"type":"user","uuid":"11111111-1111-4111-8111-111111111111","parentUuid":null,"sessionId":"22222222-2222-4222-8222-222222222222","cwd":"\#(TranscriptHistory.pathOnDisk(project)!)","message":{"role":"user","content":"Hello"}}"#
        try Data((line + "\n").utf8).write(to: sessions.appendingPathComponent("22222222-2222-4222-8222-222222222222.jsonl"))
        let store = ProjectStore(storage: storage, path: path), other = ProjectStore(storage: storage, path: home.url.path)
        accounts.choose(for: store)
        accounts.choose(for: other)
        #expect(accounts.chosen(for: store)?.name == "Work" && accounts.chosen(for: other)?.name == "Main")
        // The default one was chosen by hand, and the main one is the same folder.
        store.account = ProjectStore.defaultAccount
        accounts.choose(for: store)
        #expect(accounts.chosen(for: store)?.name == "Main")
        accounts.remove(try #require(accounts.main))
        accounts.find()
        store.account = ProjectStore.defaultAccount
        accounts.choose(for: store)
        #expect(accounts.main == nil && accounts.chosen(for: store) == nil)
    }
}
