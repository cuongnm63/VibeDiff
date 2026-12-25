import AppKit
import VibeDiffCore

// MARK: Claude accounts

extension ProjectWindowController {
    func setUpAccounts() {
        for pane in [rightPane, reviewPane] {
            pane.accountButton.target = self
            pane.accountButton.action = #selector(showAccounts(_:))
            pane.onChange = { [weak self] in self?.chatsChanged() }
        }
        accountObservers = [accounts.observe { [weak self] in
            guard let self else { return }
            for pane in [rightPane, reviewPane] { pane.updateAccounts(accounts.all, project: accounts.chosen(for: project)) }
        }, monitor.observe { [weak self] in self?.showStatus() }]
        showStatus()
    }

    private func chatsChanged() {
        showStatus()
        guard monitor.isAutomatic else { return }
        // Only next to a Claude Code that runs: a window that is just looked at asks nothing.
        for chat in rightPane.chats + reviewPane.chats where chat.isRunning {
            if monitor[chat.account].login == nil, loginsRead.insert(chat.account?.id ?? "").inserted { readLogin(of: chat.account) }
        }
    }

    private func readLogin(of account: ClaudeAccount?) {
        Task { [launcher, monitor] in
            if case .success(let launch) = await launcher(.continueLast) { _ = await monitor.readLogin(of: account, with: launch) }
        }
    }

    /// Of the shown chat, which may have begun with another account than the project has now.
    private func showStatus() {
        for pane in [rightPane, reviewPane] {
            let account = pane.current.account, login = monitor[account].login.map { ": " + Self.text($0) } ?? ""
            pane.accountButton.show(account?.name ?? ClaudeAccounts.defaultName)
            pane.accountButton.toolTip = "The Claude account of the chat\(login)"
        }
    }

    // MARK: The list

    @objc func showAccounts(_ sender: Any?) {
        if let accountPanel, accountPanel.parent != nil { return accountPanel.close() }
        guard accountPanel?.wasClosedByCurrentEvent != true, let window else { return }
        if isReviewing ? !reviewScreen.isChatShown : isOnIssues || split.sideItem.isCollapsed { showSidePane(sender) }
        // The logins that were shown last stay until Claude Code has answered again.
        let shown = chat.account, choices = ((accounts.main != nil && shown != nil ? [] : [nil]) + accounts.all).map { account in
            AccountPanel.Choice(account: account, login: monitor[account].login.map(Self.text) ?? "", isCurrent: account?.id == shown?.id)
        }
        let panel = AccountPanel(choices)
        panel.onChoose = { [weak self] in self?.use($0) }
        panel.onRename = { [weak self] in self?.askForName(of: $0) }
        panel.onRemove = { [weak self] in self?.askAndRemove($0) }
        panel.onAdd = { [weak self] in self?.askForAccount() }
        accountPanel = panel
        panel.open(below: chatPane.accountButton, of: window)
        for (index, choice) in choices.enumerated() {
            Task { [weak panel, launcher, monitor] in
                guard case .success(let launch) = await launcher(.continueLast), let login = await monitor.readLogin(of: choice.account, with: launch) else { return }
                panel?.show(login: Self.text(login), ofRow: index)
            }
        }
    }

    private static func text(_ login: ClaudeLogin) -> String { login.isLoggedIn ? login.email ?? "Logged in" : "Not logged in" }

    /// For this project from now on. A running chat stays with the account it began with, as Claude Code keeps its conversation there.
    func use(_ account: ClaudeAccount?) {
        project.account = account?.id ?? ProjectStore.defaultAccount
        for pane in [rightPane, reviewPane] { pane.updateAccounts(accounts.all, project: account) }
        if chat.account?.id != account?.id { chatPane.newChat() }
        showSidePane(nil)
    }

    /// Opens a terminal with Claude Code's own login, which continues in the browser.
    func logIn(to account: ClaudeAccount?) {
        Task { [weak self, launcher] in
            let result = await launcher(.continueLast)
            guard let self else { return }
            switch result {
            case .success(let launch): logIn(with: launch.using(account))
            case .failure: report("Claude Code was not found", "Install it, or check that your shell's PATH includes it.")
            }
        }
    }

    private func logIn(with launch: ClaudeLaunch) {
        showProject()
        codeArea.showPanel(true)
        panel.openTerminal(command: launch.loginCommand)
    }

    // MARK: Questions

    private func askForAccount() {
        window?.askForName("Add a Claude account", button: "Add", name: "", accepts: { [accounts] in accounts.accepts($0) }, text: { [accounts] name in
            let folder = (accounts.folder(for: name.isEmpty ? "name" : name) as NSString).abbreviatingWithTildeInPath
            return "It has its own login, settings, plugins and conversations, which Claude Code keeps in \(folder). This project uses it from now on.\n\nYou log in with your browser; VibeDiff does not see the password."
        }) { [weak self] name in
            guard let self else { return }
            let account = accounts.add(name)
            use(account)
            Task { [weak self, launcher] in
                guard case .success(let launch) = await launcher(.continueLast) else { self?.logIn(to: account); return }
                // The folder may be one that was used before.
                if await self?.monitor.readLogin(of: account, with: launch)?.isLoggedIn != true { self?.logIn(with: launch.using(account)) }
            }
        }
    }

    private func askForName(of account: ClaudeAccount) {
        window?.askForName("Rename \u{201C}\(account.name)\u{201D}", button: "Rename", name: account.name, accepts: { [accounts] in accounts.accepts($0, for: account) },
                   text: { _ in "Its folder stays \((account.folder as NSString).abbreviatingWithTildeInPath)." }) { [weak self] in
            self?.accounts.rename(account, to: $0)
        }
    }

    private func askAndRemove(_ account: ClaudeAccount) {
        ask("Remove \u{201C}\(account.name)\u{201D}?", "Projects that use it go back to \(ClaudeAccounts.defaultName). The login and the conversations stay in \((account.folder as NSString).abbreviatingWithTildeInPath), so you can add it again with the same name.",
            button: "Remove") { $0.accounts.remove(account) }
    }
}
