import AppKit
import VibeDiffCore

// MARK: Finding the open file in the tree, and adding, reverting and deleting files

extension ProjectWindowController {
    func setUpFiles() {
        sidebar.files.onOpened = { [weak self] in self?.code.focus() }
        sidebar.files.list.onDelete = { [weak self] in self?.askAndDelete($0.map(\.id)) }
        sidebar.changes.list.onDelete = sidebar.files.list.onDelete
        for list in [sidebar.files.list, sidebar.changes.list] {
            list.table.onCopy = { [weak self, weak list] in self?.copyFiles(list?.selectedRows.map(\.id) ?? []) }
        }
        let files = sidebar.files.list
        files.table.onCut = { [weak self, weak files] in self?.cutFiles(files?.selectedRows.map(\.id) ?? []) }
        files.table.canPaste = { [weak self] in self?.canPasteFiles == true }
        files.table.onPaste = { [weak self, weak files] in self?.pasteFiles(at: files?.selectedRow?.id) }
        code.setUpTyping()
        code.onCannotType = { [weak self] problem in
            guard let window = self?.window, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "This file cannot be changed here."
            alert.informativeText = problem
            alert.beginSheetModal(for: window)
        }
        model.onUnsaved = { [weak self] in self?.askAbout($0) }
        code.codeView.onDelete = { [weak self] in
            if let file = self?.model.selection, file.revision == nil, file.status != .deleted { self?.askAndDelete([file.path]) }
        }
    }

    /// Nothing typed is lost, and nothing that Claude Code wrote is replaced, without a word.
    private func askAbout(_ text: UnsavedText) {
        let alert = NSAlert()
        alert.messageText = "What you typed in \((text.path as NSString).lastPathComponent) is not saved."
        alert.informativeText = "\(text.problem) Saving it now replaces what is in the file."
        alert.addButton(withTitle: "Keep the File")
        alert.addButton(withTitle: "Save My Text")
        alert.addButton(withTitle: "Copy My Text")
        let answer = { [weak self] (response: NSApplication.ModalResponse) in
            if response == .alertThirdButtonReturn { Self.copy(text.text) }
            guard response == .alertSecondButtonReturn else { return }
            do { try text.write() } catch { NSAlert(error: error).runModal() }
            self?.model.start()
        }
        // A window that closes has no time for a sheet.
        if let window, window.isVisible, window.attachedSheet == nil, !isClosing { alert.beginSheetModal(for: window, completionHandler: answer) } else { answer(alert.runModal()) }
    }

    /// The open file, with the folders around it opened.
    @objc func showFiles(_ sender: Any?) {
        showSidebar(.files)
        if let path = model.selection?.path { sidebar.files.reveal(path) }
    }

    /// What is selected in the list at the left, else the open file. Folders end with a slash.
    private var selectedPaths: [String] {
        let list: TreeListView? = !sidebar.isOpen ? nil : sidebar.shown == .files ? sidebar.files.list : sidebar.shown == .changes ? sidebar.changes.list : nil
        if let rows = list?.selectedRows, !rows.isEmpty { return rows.map(\.id) }
        return model.selection.flatMap { $0.revision == nil ? [$0.path] : nil } ?? []
    }

    static func changed(_ files: [ChangedFile], in paths: [String]) -> [ChangedFile] {
        files.filter { file in paths.contains { $0 == TreeRow.rootID ? !ProjectModel.isEditors(file) : $0.hasSuffix("/") ? file.path.hasPrefix($0) : file.path == $0 } }
    }

    func fileMenu(for rows: [TreeRow]) -> NSMenu? {
        guard let first = rows.first else { return nil }
        let paths = rows.map(\.id), leaves = rows.filter { !$0.isFolder }, changed = Self.changed(model.allChanges, in: paths)
        let file = { [model] (path: String) in model.files.first { $0.path == path } ?? ChangedFile(path: path, status: .unchanged) }
        let isFree = model.activity == nil, isSingleFile = rows.count == 1 && !first.isFolder
        let addable = changed.filter { $0.status != .deleted && !$0.isConflicted }
        let run = isSingleFile && ShellScript.isOne(first.id) ? [MenuAction("Run") { [weak self] in self?.runner.run(ScriptID(file: first.id)) }] : []
        let conflicts = changed.filter(\.isConflicted), sides: [MenuAction] = conflicts.isEmpty ? [] : [
            MenuAction("Take Yours", isEnabled: isFree) { [weak self] in self?.askToTake(.ours, conflicts) },
            MenuAction("Take Theirs", isEnabled: isFree) { [weak self] in self?.askToTake(.theirs, conflicts) },
            MenuAction("Mark as Resolved", isEnabled: isFree) { [weak self] in self?.markResolved(conflicts) },
            .separator,
        ]
        return MenuAction.menu(run + sides + [
            MenuAction("Open", isEnabled: isSingleFile) { [weak self] in self?.openFile(first.id, line: nil) },
            MenuAction("Add to Claude", isEnabled: !leaves.isEmpty) { [weak self] in leaves.forEach { self?.addToClaude($0.id) } },
            .separator,
            MenuAction("Git Add", isEnabled: isFree && !addable.isEmpty) { [weak self] in self?.add(addable) },
            MenuAction("Revert\u{2026}", isEnabled: isFree && model.operation == nil && !changed.isEmpty) { [weak self] in self?.askToRevert(paths, listsAll: false) },
            MenuAction("Show Git History", isEnabled: isSingleFile) { [weak self] in self?.showHistory(of: file(first.id)) },
            .separator,
        ] + (sidebar.shown == .files ? [MenuAction(rows.count == 1 ? "Cut" : "Cut \(rows.count) Items", isEnabled: !paths.contains(TreeRow.rootID)) { [weak self] in self?.cutFiles(paths) }] : []) + [
            MenuAction(rows.count == 1 ? "Copy" : "Copy \(rows.count) Items") { [weak self] in self?.copyFiles(paths) },
        ] + (sidebar.shown == .files ? [MenuAction("Paste", isEnabled: canPasteFiles) { [weak self] in self?.pasteFiles(at: first.id) }] : []) + [
            .separator,
            MenuAction("Show in Finder") { [weak self] in self?.showInFinder(paths) },
            MenuAction(rows.count == 1 ? "Copy Path" : "Copy Paths") { [weak self] in self?.copyPaths(paths) },
            MenuAction(rows.count == 1 ? "Copy Relative Path" : "Copy Relative Paths") { Self.copy(paths.map { $0 == TreeRow.rootID ? "." : Self.plain($0) }.joined(separator: "\n")) },
            MenuAction("Delete\u{2026}", isEnabled: !paths.contains(TreeRow.rootID)) { [weak self] in self?.askAndDelete(paths) },
        ])
    }

    // MARK: Where a file is

    /// Folders end with a slash in the lists.
    private static func plain(_ path: String) -> String { path.hasSuffix("/") ? TreeRow.folderPath(path) : path }
    private func urls(_ paths: [String]) -> [URL] { model.root.map { root in paths.map { root.appendingPathComponent(Self.plain($0)) } } ?? [] }

    func copyPaths(_ paths: [String]) {
        let urls = urls(paths)
        guard !urls.isEmpty else { return NSSound.beep() }
        Self.copy(urls.map(\.path).joined(separator: "\n"))
        note(urls.count == 1 ? "Path copied" : "\(urls.count) paths copied")
    }

    /// A deleted one shows its folder.
    func showInFinder(_ paths: [String]) {
        let there = urls(paths).map { url in FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent() }
        if there.isEmpty { NSSound.beep() } else { revealInFinder(there) }
    }

    private var isInList: Bool { [sidebar.files.list, sidebar.changes.list].contains { window?.firstResponder === $0.table } }

    /// What is selected in the list that has the keyboard, else the open file.
    private var pathsAtHand: [String] {
        isInList ? selectedPaths : model.selection.map { [$0.path] } ?? selectedPaths
    }

    @objc func copyFilePath(_ sender: Any?) { copyPaths(pathsAtHand) }

    /// The files chosen in the list count when the keyboard is there, else the selected code.
    private var sendsSelection: Bool { !isInList && code.isShowingCode && code.page == nil && code.codeView.selectedCode != nil }

    var canAddFileToClaude: Bool { window?.attachedSheet == nil && (sendsSelection || pathsAtHand.contains { !$0.hasSuffix("/") }) }

    @objc func addFileToClaude(_ sender: Any?) {
        if !isInProject { return sendSelectionToClaude(sender) }
        guard canAddFileToClaude else { return NSSound.beep() }
        if sendsSelection { return sendSelectionToClaude(sender) }
        for path in pathsAtHand where !path.hasSuffix("/") { addToClaude(path) }
    }

    @objc func addSelectedFiles(_ sender: Any?) {
        let files = Self.changed(model.allChanges, in: selectedPaths).filter { $0.status != .deleted && !$0.isConflicted }
        files.isEmpty ? note("Nothing to add") : add(files)
    }

    private func add(_ files: [ChangedFile]) {
        run("Could not add to git") {
            try await $0.model.add(files)
            $0.note(files.count == 1 ? "Added" : "Added \(files.count) files")
        }
    }

    // MARK: Cut, copy and paste

    /// The state of the pasteboard after files were cut into it, in any window. They stay where they are until they are pasted.
    private static var cutFiles: Int?

    func cutFiles(_ paths: [String]) {
        guard !paths.contains(TreeRow.rootID), copyFiles(paths) else { return NSSound.beep() }
        Self.cutFiles = NSPasteboard.general.changeCount
        note(paths.count == 1 ? "Cut: paste it into a folder" : "Cut \(paths.count) items: paste them into a folder")
    }

    /// The files themselves, for the tree or Finder, and as text their paths.
    @discardableResult
    func copyFiles(_ paths: [String]) -> Bool {
        // A folder takes along what is selected in it.
        let folders = paths.filter { $0.hasSuffix("/") }, paths = paths.filter { path in !folders.contains { $0 != path && path.hasPrefix($0) } }
        let items = urls(paths).filter { FileManager.default.fileExists(atPath: $0.path) }.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setString(url.path, forType: .string)
            return item
        }
        guard !items.isEmpty else {
            NSSound.beep()
            return false
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items)
        note(items.count == 1 ? "Copied" : "Copied \(items.count) items")
        return true
    }

    private static let onlyFiles: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    var canPasteFiles: Bool { model.root != nil && window?.attachedSheet == nil && NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: Self.onlyFiles) }

    /// Into the folder `id`, or beside the file.
    func pasteFiles(at id: String?) {
        guard let root = model.root, let items = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: Self.onlyFiles) as? [URL], !items.isEmpty else { return NSSound.beep() }
        var folder = id.map { $0.hasSuffix("/") ? TreeRow.folderPath($0) : ($0 as NSString).deletingLastPathComponent } ?? ""
        // A folder that was just copied is still selected: its copy goes beside it.
        if !folder.isEmpty, items.contains(where: { $0.resolvingSymlinksInPath().path == root.appendingPathComponent(folder).resolvingSymlinksInPath().path }) {
            folder = (folder as NSString).deletingLastPathComponent
        }
        let isMove = Self.cutFiles == NSPasteboard.general.changeCount
        run(isMove ? "Could not move" : "Could not paste") { [folder] in
            if isMove { return try await $0.move(items, into: folder) }
            let copies = try await $0.model.paste(items, into: folder)
            if let first = copies.first { $0.sidebar.files.reveal(first, isNew: true) }
            $0.note(copies.count == 1 ? "Pasted" : "Pasted \(copies.count) items")
        }
    }

    private func move(_ items: [URL], into folder: String) async throws {
        // Taken once: a second paste must not look for them where they were.
        NSPasteboard.general.clearContents()
        let (all, isInGit) = try await model.move(items, into: folder), moved = all.filter { $0.from != $0.to }
        for item in moved { if let from = item.from { fileTabs.move(from, to: item.to) } }
        if let first = all.first { sidebar.files.reveal(first.to, isNew: true) }
        note(moved.isEmpty ? "Already there" : !isInGit ? "Moved, but not added to git" : moved.count == 1 ? "Moved" : "Moved \(moved.count) items")
    }

    // MARK: Delete

    func askAndDelete(_ paths: [String]) {
        guard !paths.contains(TreeRow.rootID) else { return NSSound.beep() }
        // A folder takes along what is selected in it.
        let folders = paths.filter { $0.hasSuffix("/") }
        let paths = paths.filter { path in !folders.contains { $0 != path && path.hasPrefix($0) } }
            .map { $0.hasSuffix("/") ? TreeRow.folderPath($0) : $0 }
            .filter { path in model.root.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(path).path) } == true }
        guard let first = paths.first, window?.attachedSheet == nil else { return NSSound.beep() }
        let names = paths.prefix(8).joined(separator: "\n") + (paths.count > 8 ? "\nand \(paths.count - 8) more" : "")
        let isFolder = folders.contains(first + "/")
        ask(paths.count == 1 ? "Delete \u{201C}\((first as NSString).lastPathComponent)\u{201D}?" : "Delete \(paths.count) items?",
            names + "\n\n" + (isFolder && paths.count == 1 ? "The folder goes to the Trash with everything in it." : paths.count == 1 ? "It goes to the Trash." : "They go to the Trash."),
            button: "Delete", isDestructive: true) { controller in
            controller.run("Could not delete") { try $0.model.delete(paths) }
        }
    }

    // MARK: Revert

    @objc func revertFile(_ sender: Any?) { askToRevert(selectedPaths, listsAll: false) }
    @objc func revertFiles(_ sender: Any?) { askToRevert(selectedPaths, listsAll: true) }

    /// `listsAll`: every changed file, with those in `paths` checked.
    func askToRevert(_ paths: [String], listsAll: Bool) {
        run("Could not read the changes") { controller in
            let uncommitted = try await controller.model.uncommittedFiles(), chosen = Self.changed(uncommitted.files, in: paths)
            let files = listsAll ? uncommitted.files.filter { chosen.contains($0) || controller.model.lists($0) } : chosen
            guard !files.isEmpty else { return controller.note("Nothing to revert") }
            controller.showRevert(files, checked: Set(chosen.map(\.path)), commit: uncommitted.commit, isList: listsAll || files.count > 1)
        }
    }

    func makePreview(since commit: String? = nil, mode: DiffMode? = nil) -> DiffPreview {
        DiffPreview(folder: folder, mode: mode ?? store.diffMode) { [weak model] file in
            guard let model else { throw CancellationError() }
            return try await model.read { try await $0.load(file, since: commit ?? "HEAD") }
        }
    }

    private func showRevert(_ files: [ChangedFile], checked: Set<String>, commit: String, isList: Bool) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return NSSound.beep() }
        let content = RevertViewController(files: files, checked: checked, preview: isList ? nil : makePreview(since: commit))
        let sheet = NSWindow(contentViewController: content)
        sheet.styleMask = [.titled, .resizable]
        let room = window.frame.size
        sheet.setContentSize(isList ? NSSize(width: min(560, room.width - 80), height: min(460, room.height - 120)) : NSSize(width: min(1000, room.width - 80), height: min(680, room.height - 120)))
        sheet.minSize = NSSize(width: 420, height: 300)
        var changes: (panel: PopupPanel, preview: DiffPreview)?
        content.onShow = { [weak self, weak sheet] file in
            guard let self, let sheet else { return }
            if changes == nil {
                let preview = makePreview(since: commit)
                changes = (PopupPanel(title: "", content: preview.code, size: NSSize(width: min(860, room.width - 80), height: min(600, room.height - 80))), preview)
            }
            changes?.panel.title = "Changes: \(file.path)"
            changes?.preview.show(file)
            changes?.panel.open(over: sheet, offset: 120)
        }
        content.onDone = { [weak self, weak sheet] chosen in
            changes?.panel.close()
            changes?.preview.stop()
            content.preview?.stop()
            content.onDone = { _ in }
            if let self, let sheet { self.window?.endSheet(sheet) }
            guard let chosen, !chosen.isEmpty else { return }
            self?.run("Could not revert") {
                try await $0.model.revert(chosen, to: commit)
                $0.note(chosen.count == 1 ? "Reverted" : "Reverted \(chosen.count) files")
            }
        }
        window.beginSheet(sheet)
        if isList { content.list.focus() } else { sheet.makeFirstResponder(content.preview?.code.codeView) }
    }

    // MARK: History

    func showHistory(title: String, scope: HistoryScope) {
        guard let window else { return }
        historyPanel?.close()
        let popup = HistoryPopup(log: makeLog(title: title, scope: scope), preview: makePreview())
        let panel = PopupPanel(title: title, content: popup, size: NSSize(width: min(1100, window.frame.width - 80), height: min(760, window.frame.height - 80)))
        panel.onClose = { [weak self, weak panel] in
            popup.stop()
            if self?.historyPanel === panel { self?.historyPanel = nil }
        }
        historyPanel = panel
        panel.open(over: window)
        popup.log.focus()
    }

    /// The files of a commit and what it changed in them, `file` first.
    func showCommit(_ commit: Commit, file: String? = nil) {
        showFiles(of: commit.revision, title: "\(commit.subject)  \u{00B7}  \(commit.shortID)", file: file)
    }

    /// What is different between two commits.
    func showFiles(of revision: FileRevision, title: String, file: String? = nil) {
        guard let window else { return }
        let id = (revision.parent ?? "") + revision.commit
        if let popup = commitPanel?.contentViewController as? FilesPopup, popup.id == id {
            popup.choose(file)
            commitPanel?.open(over: window)
            return
        }
        commitPanel?.close()
        let popup = FilesPopup(id: id, file: file, preview: makePreview()) { [weak model] in
            guard let model else { throw CancellationError() }
            return try await model.read { try await $0.files(of: revision) }
        }
        let panel = PopupPanel(title: title, content: popup, size: NSSize(width: min(1100, window.frame.width - 80), height: min(720, window.frame.height - 80)))
        panel.onClose = { [weak self, weak panel] in
            popup.stop()
            if self?.commitPanel === panel { self?.commitPanel = nil }
        }
        panel.addAccessory(popup.modes)
        commitPanel = panel
        panel.open(over: window)
        popup.list.focus()
    }
}
