import AppKit
import VibeDiffCore

// MARK: Claude accounts

extension ProjectWindowController {
    func setUpAccounts() {
        rightPane.onAccount = { [weak self] in self?.showAccounts(nil) }
        rightPane.onUsage = { [weak self] in self?.showUsage() }
        rightPane.onLogIn = { [weak self] in self?.logIn(to: $0) }
        rightPane.onChange = { [weak self] in self?.chatsChanged() }
        accountObservers = [accounts.observe { [weak self] in
            guard let self else { return }
            rightPane.updateAccounts(accounts.all, project: accounts.chosen(for: project))
        }, monitor.observe { [weak self] in self?.showStatus() }]
        showStatus()
    }

    private func chatsChanged() {
        showStatus()
        guard monitor.isAutomatic else { return }
        // Only next to a Claude Code that runs: a window that is just looked at asks nothing.
        for chat in rightPane.chats where chat.session.hasInitialized && !chat.isBusy { monitor.readUsage(of: chat.account, launcher: launcher) }
    }

    private func showStatus() {
        for chat in rightPane.chats {
            let status = monitor[chat.account]
            let login = chat.session.email ?? (status.login?.isLoggedIn == false ? "Not logged in" : status.login?.email)
            let name = [chat.account?.name, login].compactMap(\.self).joined(separator: " \u{00B7} ")
            chat.input.showStatus(account: name.isEmpty ? ClaudeAccounts.defaultName : name, usage: status.usage)
        }
        if let usagePopover, usagePopover.isShown { showUsage(in: usagePopover) }
    }

    // MARK: Plan usage

    func showUsage() {
        if let usagePopover, usagePopover.isShown { return usagePopover.close() }
        monitor.readUsage(of: chat.account, pause: .seconds(30), launcher: launcher)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = PlanUsageViewController()
        usagePopover = popover
        showUsage(in: popover)
        let button = chat.input.usageButton
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: button.isFlipped ? .minY : .maxY)
    }

    private func showUsage(in popover: NSPopover) {
        (popover.contentViewController as? PlanUsageViewController)?.show(monitor[chat.account], isAsking: monitor.isAskingUsage(of: chat.account))
    }

    // MARK: The menu

    @objc func showAccounts(_ sender: Any?) {
        if split.sideItem.isCollapsed { showSidePane(sender) }
        let button = chat.input.accountButton
        popUpMenu(accountMenu(), NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 4 : -4), button)
    }

    /// The logins the menu showed last are shown until Claude Code has answered again.
    func accountMenu() -> NSMenu {
        let shown = chat.account
        let choices: [ClaudeAccount?] = (accounts.main != nil && shown != nil ? [] : [nil]) + accounts.all
        func quoted(_ account: ClaudeAccount?) -> String { "\u{201C}\(account?.name ?? ClaudeAccounts.defaultName)\u{201D}" }
        var actions = choices.map { account in
            MenuAction(account?.name ?? ClaudeAccounts.defaultName) { [weak self] in self?.use(account) }
        }
        actions += [.separator,
                    MenuAction("Add Account\u{2026}") { [weak self] in self?.askForAccount() },
                    MenuAction("Log In to \(quoted(shown))") { [weak self] in self?.logIn(to: shown) }]
        // It may have been removed while its chat is still open.
        if let shown, accounts.all.contains(where: { $0.id == shown.id }) {
            actions += [MenuAction("Rename \(quoted(shown))\u{2026}") { [weak self] in self?.askForName(of: shown) },
                        MenuAction("Remove \(quoted(shown))\u{2026}") { [weak self] in self?.askAndRemove(shown) }]
        }
        actions += [.separator, MenuAction("Update Claude Code\u{2026}") { [weak self] in self?.updateClaude() }]
        let menu = MenuAction.menu(actions)
        showVersion(in: menu)
        for (account, item) in zip(choices, menu.items) {
            item.state = account?.id == shown?.id ? .on : .off
            item.subtitle = monitor[account].login.map(Self.text) ?? " "
        }
        showLogins(of: choices, in: menu)
        return menu
    }

    private func showLogins(of choices: [ClaudeAccount?], in menu: NSMenu) {
        for (index, account) in choices.enumerated() {
            Task { [launcher, monitor] in
                guard case .success(let launch) = await launcher(.continueLast), let login = await monitor.readLogin(of: account, with: launch) else { return }
                menu.items[index].subtitle = Self.text(login)
            }
        }
    }

    /// A chat keeps the version it began with; the next one has the new one by itself.
    private func showVersion(in menu: NSMenu) {
        guard let item = menu.items.last else { return }
        item.subtitle = " "
        Task { [launcher] in
            if case .success(let launch) = await launcher(.continueLast), let version = launch.installedVersion { item.subtitle = "Installed: \(version). New chats use the latest one." }
        }
    }

    func updateClaude() {
        Task { [weak self, launcher] in
            let result = await launcher(.continueLast)
            guard let self else { return }
            switch result {
            case .success(let launch):
                codeArea.showPanel(true)
                panel.openTerminal(command: launch.updateCommand)
            case .failure: report("Claude Code was not found", "Install it, or check that your shell's PATH includes it.")
            }
        }
    }

    private static func text(_ login: ClaudeLogin) -> String { login.isLoggedIn ? login.email ?? "Logged in" : "Not logged in" }

    /// For this project from now on. A conversation stays with the account it began with, as Claude Code keeps it there.
    func use(_ account: ClaudeAccount?) {
        project.account = account?.id ?? ProjectStore.defaultAccount
        rightPane.updateAccounts(accounts.all, project: account)
        if chat.account?.id != account?.id { rightPane.newChat() }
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
        codeArea.showPanel(true)
        panel.openTerminal(command: launch.loginCommand)
    }

    // MARK: Questions

    private func askForAccount() {
        askForName("Add a Claude account", button: "Add", name: "", accepts: { [accounts] in accounts.accepts($0) }, text: { [accounts] name in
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
        askForName("Rename \u{201C}\(account.name)\u{201D}", button: "Rename", name: account.name, accepts: { [accounts] in accounts.accepts($0, for: account) },
                   text: { _ in "Its folder stays \((account.folder as NSString).abbreviatingWithTildeInPath)." }) { [weak self] in
            self?.accounts.rename(account, to: $0)
        }
    }

    private func askAndRemove(_ account: ClaudeAccount) {
        ask("Remove \u{201C}\(account.name)\u{201D}?", "Projects that use it go back to \(ClaudeAccounts.defaultName). The login and the conversations stay in \((account.folder as NSString).abbreviatingWithTildeInPath), so you can add it again with the same name.",
            button: "Remove") { $0.accounts.remove(account) }
    }

    private func askForName(_ title: String, button: String, name: String, accepts: @escaping (String) -> Bool, text: @escaping (String) -> String, then work: @escaping (String) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        let field = NameField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name, such as Work"
        field.stringValue = name
        let confirm = alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        field.onChange = { [weak alert, weak confirm] name in
            alert?.informativeText = text(name)
            confirm?.isEnabled = accepts(name)
        }
        field.onChange(field.name)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn, accepts(field.name) { work(field.name) }
        }
    }
}

private final class NameField: NSTextField {
    var onChange: (String) -> Void = { _ in }
    var name: String { stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onChange(name)
    }
}
