import AppKit
import VibeDiffCore

// MARK: Tabs of files, chats, terminals and scripts

extension ProjectWindowController {
    func setUpTabs() {
        fileTabs.onAdd = { [weak self] in self?.goToFile(nil) }
        fileTabs.onChoose = { [weak self] in self?.showProject() }
        code.keepsPlace = { [weak self] path in self?.fileTabs.tabs.contains { $0.id == path } ?? false }
        finder.mark = { [weak self] path in self?.model.allChanges.first { $0.path == path }.flatMap { FileMark($0) } }
        code.codeView.onSendSelection = { [weak self] in self?.sendSelectionToClaude(nil) }
        finder.onOpen = { [weak self] path, line in self?.openFile(path, line: line) }
        finder.onOpenFolder = { [weak self] path in
            guard let self else { return }
            showProject()
            showSidebar(.files)
            sidebar.files.reveal(path)
            sidebar.files.focus()
        }
    }

    /// Opens a file that was asked for, as it is in the changes if it is one of them and no line was named.
    func openFile(_ path: String, line: Int?, showsWhole: Bool? = true) {
        if line == nil, let file = model.files.first(where: { $0.path == path }) { model.selection = file } else { model.open(path: path, line: line, showsWhole: showsWhole) }
        model.keepSelection()
        code.focus()
    }

    /// Puts the selected code in the input of the shown chat.
    @objc func sendSelectionToClaude(_ sender: Any?) {
        if isReviewing { return reviewScreen.review?.shownDiff?.preview.code.codeView.onSendSelection?() ?? () }
        if isOnIssues { return NSSound.beep() }
        guard let file = model.selection else { return NSSound.beep() }
        sendSelection(of: code.codeView, in: file)
    }

    /// The code can also be in a window of its own.
    func sendSelection(of view: CodeView, in file: ChangedFile) {
        guard let code = view.selectedCode else { return NSSound.beep() }
        view.hideSendButton()
        let version = file.revision.map { "\(code.isOld ? "the version before " : "")\($0.pullRequest.map { "\($0.service.request) \($0.repository)\($0.label)" } ?? "commit \($0.shortCommit)")" } ?? (code.isOld ? "the version before the changes" : nil)
        let path = code.isOld ? file.oldPath ?? file.path : file.path
        showSidePane(nil)
        chat.paste(ClaudeMention.selection(path: path, lines: code.lines, version: version, text: code.text))
        window?.makeKeyAndOrderFront(nil)
    }

    /// For the user to say what Claude should look at; nothing is sent.
    func sendToClaude(_ text: String) {
        showSidePane(nil)
        chat.paste(text)
    }

    /// Names a file in the input of the shown chat. The keyboard stays, as more files may follow.
    func addToClaude(_ path: String) {
        if split.sideItem.isCollapsed {
            split.sideItem.isCollapsed = false
            rightPane.startShown()
        }
        chat.paste(ClaudeMention.file(path))
    }

    @objc func goToFile(_ sender: Any?) {
        dropdown?.close()
        searchPanel.close(restoringFocus: true)
        if let content = window?.contentView { finder.open(over: content) }
    }

    /// Closes the tab where the keyboard is, never the window.
    @objc func closeTab(_ sender: Any?) { closeTab(in: NSApp.keyWindow) }

    func closeTab(in key: NSWindow?) {
        // A panel that cannot be the main window, such as About, passes its commands on to the window behind it.
        if let key, key !== window, key !== dropdown { return key.performClose(nil) }
        if let dropdown, dropdown.isVisible { return dropdown.close() }
        for floating in [finder, searchPanel] as [FloatingPanel] where floating.isOpen { return floating.close(restoringFocus: true) }
        let closed = if rightPane.hasFocus { rightPane.closeShown() } else if isReviewing { reviewScreen.close() } else if isOnIssues { issueScreen.close() } else if panel.hasFocus { panel.closeShown() } else { fileTabs.closeShown() }
        if isReviewing { watchReviews() }
        if isOnIssues { watchIssues() }
        if !closed { onBoundary() }
    }

    /// Of the kind where the keyboard is: a chat, a terminal, or a file to choose.
    @objc func newTab(_ sender: Any?) {
        if rightPane.hasFocus { newChat(sender) } else if panel.hasFocus { newTerminal(sender) } else { goToFile(sender) }
    }

    @objc func nextTab(_ sender: Any?) { stepTab(1) }
    @objc func previousTab(_ sender: Any?) { stepTab(-1) }

    /// Where the keyboard is.
    var tabCount: Int {
        if rightPane.hasFocus { rightPane.chats.count } else if !isInProject { 0 } else if panel.hasFocus { panel.tabs.count } else { fileTabs.tabs.count }
    }

    private func stepTab(_ offset: Int) {
        if rightPane.hasFocus { rightPane.step(offset) } else if panel.hasFocus { panel.step(offset) } else { fileTabs.step(offset) }
    }
}

extension NSViewController {
    /// Asks in the window before something that still works is ended; without a window it goes on.
    func askToClose(_ title: String, _ text: String, then close: @escaping () -> Void) {
        guard let window = view.window else { return close() }
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Close \u{201C}\(title)\u{201D}?"
        alert.informativeText = text
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { close() }
        }
    }
}
