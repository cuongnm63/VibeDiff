import AppKit
import VibeDiffCore

// MARK: Left pane, terminals and scripts

extension ProjectWindowController {
    func setUpScripts() {
        strip.onChoose = { [weak self] content in
            guard let self else { return }
            if !content.isScreen, sidebar.shown == content, !split.changesItem.isCollapsed { split.toggle(split.changesItem) } else { showSidebar(content) }
        }
        strip.onScripts = { [weak self] in self?.toggleScriptList(nil) }
        runner.onChange = { [weak self] in
            self?.showScripts()
            self?.followInstalls()
        }
        model.onInstall = { [weak self] in self?.askToInstall(on: $0, in: $1) }
        runner.onShow = { [weak self] run in
            guard let self else { return }
            let hadFocus = panel.hasFocus
            panel.show(run)
            showPanel()
            if hadFocus { panel.focus() }
        }
        strip.onTerminal = { [weak self] in self?.toggleTerminal(nil) }
        panel.onHide = { [weak self] in self?.hidePanel() }
        panel.onLostKeyboard = { [weak self] in self?.code.focus() }
        panel.onChange = { [weak self] in self?.panelChanged() }
        scriptButton.target = self
        scriptButton.action = #selector(chooseScript(_:))
        scriptButton.toolTip = "Run a script that was used in this project"
        for (button, action) in [(runButton, #selector(runScript(_:))), (stopButton, #selector(stopScript(_:)))] {
            button.target = self
            button.action = action
        }
        showScripts()
    }

    @objc func toggleScriptList(_ sender: Any?) {
        if isInProject, sidebar.areScriptsShown, !split.changesItem.isCollapsed {
            sidebar.showsScripts = false
            showSidebar()
        } else {
            showScriptList(sender)
        }
    }

    /// Opens the pane on this list and gives it the keyboard.
    func showSidebar(_ content: SidebarViewController.Content) {
        if !content.isScreen, split.changesItem.isCollapsed { split.changesItem.isCollapsed = false }
        sidebar.show(content)
        showSidebar()
        sidebar.focus()
    }

    func showSidebar() {
        sidebar.isOpen = !split.changesItem.isCollapsed
        strip.show(!isInProject || sidebar.isOpen ? sidebar.shown : nil, hasScripts: model.hasScripts, showsScripts: isInProject && sidebar.isOpen && sidebar.areScriptsShown)
        showScreen()
        showPanelInStrip()
        watchReviews()
        watchIssues()
    }

    func showScripts() {
        panel.update()
        sidebar.scripts.update()
        let chosen = runner.chosen
        let isActive = chosen.map(runner.isActive) ?? false
        if let chosen { scriptButton.show(runner.title(chosen), badge: runner.runningCount) }
        strip.showRunning(runner.runningCount)
        runButton.show(isActive ? "arrow.clockwise" : "play.fill", isActive ? "Restart" : "Run", shortcut: Shortcuts.shared.text(#selector(ProjectWindowController.runScript(_:))), color: .systemGreen)
        stopButton.show("stop.fill", "Stop", shortcut: Shortcuts.shared.text(#selector(ProjectWindowController.stopScript(_:))), color: .systemRed)
        stopButton.isEnabled = isActive
        for identifier in [Self.scriptItem, Self.runItem, Self.stopItem] { showToolbarItem(identifier, chosen != nil) }
        showToolbarItem(Self.nodeItem, !model.packages.isEmpty)
    }

    /// Before macOS 15 a toolbar item cannot be hidden, so it leaves the toolbar.
    func showToolbarItem(_ identifier: NSToolbarItem.Identifier, _ isShown: Bool, canHide: Bool = ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 15, minorVersion: 0, patchVersion: 0))) {
        guard let toolbar = window?.toolbar else { return }
        let index = toolbar.items.firstIndex { $0.itemIdentifier == identifier }
        if canHide, #available(macOS 15, *) {
            if let index, toolbar.items[index].isHidden == isShown { toolbar.items[index].isHidden = !isShown }
        } else if let index, !isShown {
            toolbar.removeItem(at: index)
        } else if index == nil, isShown {
            let order = toolbarDefaultItemIdentifiers(toolbar), place = order.firstIndex(of: identifier) ?? order.count
            toolbar.insertItem(withItemIdentifier: identifier, at: toolbar.items.count { (order.firstIndex(of: $0.itemIdentifier) ?? 0) < place })
        }
    }

    // MARK: Packages of another branch

    @objc func toggleInstallQuestion(_ sender: Any?) { store.asksToInstall.toggle() }

    /// Takes the place of an earlier question, which was about another branch; without folders there is nothing to ask any more.
    private func askToInstall(on branch: String, in folders: [String]) {
        if let installQuestion { window?.endSheet(installQuestion.window, returnCode: .abort) }
        installQuestion = nil
        guard !folders.isEmpty else { return }
        guard store.asksToInstall else { return model.answeredInstall() }
        guard let window, window.isVisible, let root = model.root else { return }
        let commands = folders.map { folder in "\(PackageManager.used(in: folder, root: root).rawValue) install" + (folder.isEmpty ? "" : " in \(folder)") }
        let alert = NSAlert()
        alert.messageText = "Install the packages of \u{201C}\(branch)\u{201D}?"
        alert.informativeText = "A package.json or its lock file differs on this branch. VibeDiff will run:\n\n" + commands.joined(separator: "\n")
        let install = alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1B}"
        // It comes by itself: a Return that was meant for a terminal must not answer it.
        if chat.hasFocus || panel.hasFocus { install.keyEquivalent = "" }
        installQuestion = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, installQuestion === alert else { return }
            installQuestion = nil
            // The branch may have changed a moment ago; then it is asked again.
            guard response != .abort, model.head == .branch(branch) else { return }
            model.answeredInstall()
            if response == .alertFirstButtonReturn { installPackages(in: folders) }
        }
    }

    /// Its output comes into view, except while the keyboard is in the panel: what is typed there must not go into it.
    func installPackages(in folders: [String]) {
        let isShown = codeArea.isPanelShown, shows = !(isShown && panel.hasFocus)
        if installs.isEmpty, (panel.shown as? ScriptRun)?.script.isInstall != true { panelBeforeInstalls = (isShown, panel.shown) }
        for script in folders.map(ScriptID.init(installIn:)) {
            installs.insert(script)
            runner.run(script, shows: shows)
        }
    }

    /// One that worked goes away by itself; what one says that failed stays.
    private func followInstalls() {
        for script in installs {
            guard let run = runner.run(of: script) else { installs.remove(script); continue }
            guard !run.isActive else { continue }
            installs.remove(script)
            guard run.state == .ended(exitCode: 0) else { continue }
            note("Packages installed")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.closeInstall(run)
            }
        }
    }

    private func closeInstall(_ run: ScriptRun) {
        let wasShown = panel.shown === run
        guard run.state == .ended(exitCode: 0), runner.run(of: run.script) === run, !(wasShown && panel.hasFocus) else { return }
        runner.close(run)
        guard wasShown, !runner.runs.contains(where: \.script.isInstall), let before = panelBeforeInstalls else { return }
        panelBeforeInstalls = nil
        if let tab = before.tab, panel.tabs.contains(where: { $0 === tab }) { panel.show(tab) }
        if !before.isShown, codeArea.isPanelShown { hidePanel() }
    }

    // MARK: The panel below the code

    /// Opens the panel; with a terminal if asked to, or if there is nothing else to show.
    func showPanel(withTerminal: Bool = false) {
        showProject()
        placePanel(withTerminal: withTerminal)
    }

    func placePanel(withTerminal: Bool = false) {
        if withTerminal || panel.shown == nil { panel.showTerminal() }
        codeArea.showPanel(true)
        panelChanged()
    }

    func hidePanel() {
        let hadFocus = panel.hasFocus
        codeArea.showPanel(false)
        panelChanged()
        if hadFocus { code.focus() }
    }

    private func panelChanged() {
        showPanelInStrip()
        if codeArea.isPanelShown { (panel.shown as? GitLogViewController)?.refresh() }
        store.showsTerminal = codeArea.isPanelShown && panel.isTerminalShown
    }

    private func showPanelInStrip() {
        let isShown = isInProject && codeArea.isPanelShown
        strip.showTerminal(isShown && panel.isTerminalShown)
        strip.showGit(isShown && panel.isGitLogShown)
    }

    @objc func togglePanel(_ sender: Any?) {
        if !showProject(), codeArea.isPanelShown { hidePanel() } else { showPanel(); panel.focus() }
    }

    /// Hides a terminal that is shown; from a script it changes to the terminal.
    @objc func toggleTerminal(_ sender: Any?) {
        if !showProject(), codeArea.isPanelShown, panel.isTerminalShown { hidePanel() } else { showTerminal(sender) }
    }

    @objc func showTerminal(_ sender: Any?) {
        showPanel(withTerminal: true)
        panel.focus()
    }

    @objc func newTerminal(_ sender: Any?) {
        showProject()
        codeArea.showPanel(true)
        panel.openTerminal()
    }

    @objc func runScript(_ sender: Any?) { if let chosen = runner.chosen { runner.run(chosen) } }
    @objc func stopScript(_ sender: Any?) { if let chosen = runner.chosen { runner.stop(chosen) } }

    @objc func chooseScript(_ sender: Any?) {
        guard !closesOpenDropdown(of: scriptButton) else { return }
        let list = FilterListView(twoLines: false, label: "Scripts used in this project")
        list.emptyText = "No script was run yet"
        let scripts = { [runner] in runner.history }
        func id(_ script: ScriptID) -> String { script.folder + (script.isFile ? "\n\n" : "\n") + script.name }
        let show = { [weak self, weak list] in
            guard let self else { return }
            list?.rows = scripts().map { script in
                .init(id: id(script), title: self.runner.title(script), trailing: self.runner.isActive(script) ? "Running" : "",
                      isCurrent: script == self.runner.chosen)
            }
        }
        list.onChoose = { [weak self] row in
            self?.dropdown?.close()
            guard let self, let script = scripts().first(where: { id($0) == row.id }) else { return }
            // As in the list at the left: one that runs is never ended by choosing it.
            if runner.isActive(script) { runner.show(script) } else { runner.run(script) }
        }
        list.onRemove = { [weak self] row in
            if let script = scripts().first(where: { id($0) == row.id }) { self?.runner.forget(script) }
            show()
        }
        show()
        open(list, below: scriptButton, footer: "All Scripts\u{2026}") { [weak self] in self?.showScriptList(nil) }
    }
}
