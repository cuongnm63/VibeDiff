import AppKit
import VibeDiffCore

// MARK: Left pane, terminals and scripts

extension ProjectWindowController {
    func setUpScripts() {
        strip.onChoose = { [weak self] content in
            guard let self else { return }
            if sidebar.shown == content, !split.changesItem.isCollapsed { split.toggle(split.changesItem) } else { showSidebar(content) }
        }
        runner.onChange = { [weak self] in self?.showScripts() }
        runner.onShow = { [weak self] run in
            guard let self else { return }
            let hadFocus = panel.hasFocus
            panel.show(run)
            showPanel()
            if hadFocus { panel.focus() }
        }
        rightPane.onShowTerminal = { [weak self] in self?.showTerminal(nil) }
        strip.onTerminal = { [weak self] in self?.toggleTerminal(nil) }
        panel.onHide = { [weak self] in self?.hidePanel() }
        panel.onLostKeyboard = { [weak self] in self?.code.focus() }
        panel.onChange = { [weak self] in self?.panelChanged() }
        scriptButton.target = self
        scriptButton.action = #selector(chooseScript(_:))
        scriptButton.toolTip = "Run a script that was used in this project"
        for (button, action) in [(runButton, #selector(runScript(_:))), (stopButton, #selector(stopScript(_:)))] {
            button.bezelStyle = .toolbar
            button.refusesFirstResponder = true
            button.target = self
            button.action = action
        }
        stopButton.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop")
        stopButton.toolTip = "Stop (\u{2325}\u{21E7}\u{2318}R)"
        showScripts()
    }

    /// Opens the pane on this list and gives it the keyboard.
    func showSidebar(_ content: SidebarViewController.Content) {
        if split.changesItem.isCollapsed { split.changesItem.isCollapsed = false }
        sidebar.show(content)
        showSidebar()
        sidebar.focus()
    }

    func showSidebar() {
        sidebar.isOpen = !split.changesItem.isCollapsed
        strip.show(sidebar.isOpen ? sidebar.shown : nil, hasScripts: !model.packages.isEmpty)
        watchReviews()
    }

    func showScripts() {
        panel.update()
        sidebar.scripts.update()
        let chosen = runner.chosen
        let isActive = chosen.map(runner.isActive) ?? false
        if let chosen { scriptButton.show(runner.title(chosen), badge: runner.runningCount) }
        strip.showRunning(runner.runningCount)
        let symbol = isActive ? "arrow.clockwise" : "play.fill"
        runButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: isActive ? "Restart" : "Run")
        runButton.contentTintColor = isActive ? nil : .systemGreen
        runButton.toolTip = isActive ? "Restart (\u{2325}\u{2318}R)" : "Run (\u{2325}\u{2318}R)"
        stopButton.isEnabled = isActive
        stopButton.contentTintColor = isActive ? .systemRed : nil
        for item in window?.toolbar?.items ?? [] where [scriptButton, runButton, stopButton].contains(where: { $0 === item.view }) {
            if item.isHidden != (chosen == nil) { item.isHidden = chosen == nil }
        }
        if let item = window?.toolbar?.items.first(where: { $0.view === nodeButton }), item.isHidden != model.packages.isEmpty { item.isHidden = model.packages.isEmpty }
    }

    // MARK: The panel below the code

    /// Opens the panel; with a terminal if asked to, or if there is nothing else to show.
    func showPanel(withTerminal: Bool = false) {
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
        let isShown = codeArea.isPanelShown && panel.isTerminalShown
        strip.showTerminal(isShown)
        strip.showGit(codeArea.isPanelShown && panel.isGitLogShown)
        if codeArea.isPanelShown { (panel.shown as? GitLogViewController)?.refresh() }
        store.showsTerminal = isShown
    }

    @objc func togglePanel(_ sender: Any?) {
        if codeArea.isPanelShown { hidePanel() } else { showPanel(); panel.focus() }
    }

    /// Hides a terminal that is shown; from a script it changes to the terminal.
    @objc func toggleTerminal(_ sender: Any?) {
        if codeArea.isPanelShown, panel.isTerminalShown { hidePanel() } else { showTerminal(sender) }
    }

    @objc func showTerminal(_ sender: Any?) {
        showPanel(withTerminal: true)
        panel.focus()
    }

    @objc func newTerminal(_ sender: Any?) {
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
        func id(_ script: ScriptID) -> String { script.folder + "\n" + script.name }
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
        open(list, below: scriptButton, footer: "All Scripts\u{2026}") { [weak self] in self?.showSidebar(.scripts) }
    }
}
