import AppKit
import VibeDiffCore

// MARK: The git log, the history of files and lines, and who wrote a line

extension ProjectWindowController {
    func setUpHistory() {
        strip.onGit = { [weak self] in self?.toggleGitLog(nil) }
        let view = code.codeView
        code.sticky.onChange = { [weak self] in self?.showStickyAuthors(of: $0) }
        view.onClickLine = { [weak self] in self?.showAuthor(of: $0) }
        view.onShowCommit = { [weak self] in self?.showGitLog(commit: $0) }
        view.onMenu = { [weak self] in self?.codeMenu() }
        for list in [sidebar.changes.list, sidebar.files.list] {
            list.onMenu = { [weak self, weak list] row in
                guard let self, let list else { return nil }
                let rows = list.rows(with: row)
                return list === changes.list && changes.source == .lastCommit ? pastFileMenu(for: rows) : fileMenu(for: rows)
            }
        }
    }

    // MARK: Tabs

    @objc func toggleGitLog(_ sender: Any?) {
        if codeArea.isPanelShown, panel.isGitLogShown { hidePanel() } else { showGitLog() }
    }

    @objc func showGitLogItem(_ sender: Any?) { showGitLog() }

    func showGitLog(commit: String? = nil) {
        let log = panel.histories.first { $0.scope == nil } ?? makeLog(title: "Git Log", scope: nil)
        show(log)
        if let commit { log.show(commit: commit) }
    }

    private func show(_ log: GitLogViewController) {
        panel.show(log)
        codeArea.showPanel(true, atLeast: 280)
        showPanel()
        log.refresh()
        log.focus()
    }

    func makeLog(title: String, scope: HistoryScope?) -> GitLogViewController {
        let log = GitLogViewController(model: model, title: title, scope: scope)
        log.onOpen = { [weak self, weak log] file in
            if let commit = log?.selectedCommit { self?.showCommit(commit, file: file.path) }
        }
        log.onOpenCommit = { [weak self] in self?.showCommit($0) }
        log.onCommitMenu = { [weak self] in self?.menu(for: $0) }
        log.onBranchMenu = { [weak self] in self?.menu(for: $0, isCurrent: $1) }
        return log
    }

    /// `file` can be a version of the past; its history is still that of the file.
    func showHistory(of file: ChangedFile) {
        // Git knows a file that was only just renamed by its old name.
        let path = file.revision == nil ? file.oldPath ?? file.path : file.path
        showHistory(title: "History: \((file.path as NSString).lastPathComponent)", scope: .file(path))
    }

    @objc func showFileHistory(_ sender: Any?) {
        if let file = model.selection { showHistory(of: file) }
    }

    @objc func showSelectionHistory(_ sender: Any?) {
        guard let file = model.selection, let code = code.codeView.selectedCode else { return NSSound.beep() }
        let name = (file.path as NSString).lastPathComponent
        let title = "History: \(name):\(code.lines.lowerBound)" + (code.lines.count > 1 ? "-\(code.lines.upperBound)" : "")
        let base = model.baseCommit
        run("Could not find the history of these lines") { controller in
            let scope: HistoryScope?
            if code.isOld {
                scope = (file.revision.map(\.parent) ?? base).map { .lines(code.lines, path: file.oldPath ?? file.path, revision: $0) }
            } else if let revision = file.revision {
                scope = .lines(code.lines, path: file.path, revision: revision.commit)
            } else {
                scope = controller.isNew(file) ? nil : try await controller.model.read { try await $0.committedLines(code.lines, of: file) }
            }
            guard let scope else { return controller.report("No history yet", "These lines are new: no commit has them.") }
            controller.showHistory(title: title, scope: scope)
        }
    }

    // MARK: Menus

    private func codeMenu() -> NSMenu? {
        guard let file = model.selection, code.isShowingCode else { return nil }
        let view = code.codeView, hasSelection = view.selectedCode != nil
        return MenuAction.menu([
            MenuAction("Copy", isEnabled: view.hasSelection) { view.copy(nil) },
            MenuAction("Send Selection to Claude", isEnabled: hasSelection) { [weak self] in self?.sendSelectionToClaude(nil) },
            MenuAction("Add File to Claude") { [weak self] in self?.addToClaude(file) },
            .separator,
            MenuAction("Show History for Selection", isEnabled: hasSelection) { [weak self] in self?.showSelectionHistory(nil) },
            MenuAction("Show Git History") { [weak self] in self?.showHistory(of: file) },
            .separator,
            MenuAction("Show in Finder") { [weak self] in self?.showInFinder([file.path]) },
            MenuAction("Copy Path") { [weak self] in self?.copyPaths([file.path]) },
        ])
    }

    private func menu(for commit: Commit) -> NSMenu {
        let isFree = model.operation == nil && model.activity == nil
        return MenuAction.menu([
            MenuAction("Show Changes") { [weak self] in self?.showCommit(commit) },
            .separator,
            MenuAction("Check Out \(commit.shortID)\u{2026}", isEnabled: isFree) { [weak self] in self?.askAndCheckOut(commit) },
            MenuAction("New Branch from \(commit.shortID)\u{2026}", isEnabled: isFree) { [weak self] in self?.askForBranch(at: commit) },
            .separator,
            MenuAction("Copy Commit Number") { Self.copy(commit.id) },
        ])
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Going to a commit

    private func askAndCheckOut(_ commit: Commit) {
        ask("Check out \(commit.shortID)?", "\u{201C}\(commit.subject)\u{201D}\n\nThe files of the project change to how they were then. You will be on no branch: to go back, choose one at the top of the window."
            + (hasRunningCommand ? "\n\n\(busyText) in this folder." : ""), button: "Check Out") {
            $0.run("Could not check out \(commit.shortID)") { $0.tell(try await $0.model.checkOut(commit.id), target: commit.shortID) }
        }
    }

    private func askForBranch(at commit: Commit) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "New branch from \(commit.shortID)"
        alert.informativeText = "\u{201C}\(commit.subject)\u{201D}\n\nThe files of the project change to how they were then, on a branch of this name." + (hasRunningCommand ? "\n\n\(busyText) in this folder." : "")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { return }
            self?.run("Could not create \u{201C}\(name)\u{201D}") { $0.tell(try await $0.model.createBranch(name, at: commit.id), target: name) }
        }
    }

    // MARK: Who wrote a line

    /// No commit has it, also while the list of changes leaves it out.
    private func isNew(_ file: ChangedFile) -> Bool {
        file.revision == nil && (file.status == .added || model.unversioned.contains { $0.path == file.path })
    }

    /// The names behind the lines that stay at the top. Each is asked for once, until the text is another one.
    private func showStickyAuthors(of lines: [Int]) {
        stickyTask?.cancel()
        guard let file = model.selection, file.revision?.pullRequest == nil, !isNew(file), let text = code.codeView.diff?.new else { return }
        if stickySource?.id != file.id || stickySource?.text != text {
            stickySource = (file.id, text)
            code.sticky.authors = [:]
        }
        stickyTask = Task { [weak self] in
            // Many functions pass by while the user scrolls.
            try? await Task.sleep(for: .milliseconds(250))
            for line in lines {
                guard !Task.isCancelled, let self, code.sticky.authors[line] == nil else { continue }
                let author = try? await model.read { try await $0.author(ofLine: line + 1, path: file.path, revision: file.revision?.commit) }
                guard !Task.isCancelled, stickySource?.id == file.id, stickySource?.text == text else { return }
                if case .commit(_, let name, _, _)? = author { code.sticky.authors[line] = name }
            }
        }
    }

    private func showAuthor(of key: CodeView.LineKey) {
        // The commits of a pull request may not be here.
        guard let file = model.selection, file.revision?.pullRequest == nil else { return }
        authorTask?.cancel()
        let isOld = key.side == .old
        let revision = isOld ? file.revision.map(\.parent) ?? model.baseCommit : file.revision?.commit
        let path = isOld ? file.oldPath ?? file.path : file.path
        authorTask = Task { [weak self] in
            // The caret passes many lines while a key is held down.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            guard let model = self?.model, let isNew = self?.isNew(file),
                  let author = isNew ? .uncommitted : try? await model.read({ try await $0.author(ofLine: key.line + 1, path: path, revision: revision) }),
                  !Task.isCancelled, let self, self.model.selection?.id == file.id else {
                if !Task.isCancelled { self?.code.codeView.showNote(nil, for: key) }
                return
            }
            switch author {
            case .uncommitted: code.codeView.showNote(.init(text: "Not committed yet"), for: key)
            case .commit(let id, let name, let date, let subject):
                let when = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: .now)
                code.codeView.showNote(.init(text: "\(name), \(when)", commit: id, toolTip: "\(subject)\nClick to show the commit"), for: key)
            }
        }
    }
}

extension ProjectWindowController {
    /// For files of the last commit, which only show what it did.
    func pastFileMenu(for rows: [TreeRow]) -> NSMenu? {
        guard !rows.isEmpty else { return nil }
        let paths = rows.map(\.id)
        return MenuAction.menu([
            MenuAction("Show in Finder") { [weak self] in self?.showInFinder(paths) },
            MenuAction(paths.count == 1 ? "Copy Path" : "Copy Paths") { [weak self] in self?.copyPaths(paths) },
        ])
    }
}
