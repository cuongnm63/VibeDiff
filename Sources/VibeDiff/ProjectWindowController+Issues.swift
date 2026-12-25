import AppKit
import VibeDiffCore

// MARK: Issues of Linear

extension ProjectWindowController {
    private static let keyPage = URL(string: "https://linear.app/settings/account/security")!

    func setUpIssues() {
        let list = sidebar.issues
        list.onOpen = { [weak self] in self?.showIssue($0.number, $0) }
        list.onConnect = { [weak self] in self?.askForLinearKey() }
        list.onDisconnect = { [weak self] in self?.askToDisconnect() }
        list.onSettings = { [weak self] in self?.showProjectSettings(nil) }
        issueButton.target = self
        issueButton.action = #selector(showIssueOfBranch(_:))
        linearObserver = linear.observe { [weak self] in
            self?.sidebar.issues.update()
            self?.issueScreen.issue?.update()
            self?.showBranchIssue()
            self?.reviewScreen.review?.updateIssue()
        }
        strip.showIssues(showsIssues)
        list.projects = project.linear.projects
    }

    @objc func showIssues(_ sender: Any?) { if showsIssues { showSidebar(.issues) } else { NSSound.beep() } }

    /// Only what can be seen is asked for again and again.
    func watchIssues() {
        let shown = issueScreen.issue?.number
        sidebar.issues.shown = shown
        linear.watch(self, list: isOnIssues, issue: isOnIssues ? shown : nil)
    }

    func showIssue(_ number: String, _ summary: LinearIssue? = nil) {
        guard showsIssues else { return }
        if !isOnIssues { showSidebar(.issues) }
        if issueScreen.issue?.number != number {
            let issue = IssueViewController(number: number, summary: summary, monitor: linear)
            issue.isOnBranch = { [weak self] in self?.branchIssue?.number == number }
            issue.onBranch = { [weak self] in self?.askForBranch(for: $0) }
            issue.onSendToClaude = { [weak self] in self?.sendToClaude($0) }
            issue.onOpen = { [weak self] in self?.showIssue($0.number, $0) }
            issue.onOpenParent = { [weak self] in self?.showIssue($0.number) }
            issue.onFail = { [weak self] in self?.report($0, $1) }
            issueScreen.show(issue)
        }
        issueScreen.issue?.focus()
        watchIssues()
    }

    // MARK: To Claude

    static let usualIssueCommand = "/linear-task"

    /// Only if Claude Code knows it, for this account or in this project.
    var knownIssueCommand: String? {
        let folders = [accounts.chosen(for: project)?.folder ?? accounts.home + "/.claude", model.root.map { $0.path + "/.claude" }].compactMap(\.self)
        return folders.contains { ClaudeAccount.skills(in: $0).contains(String(Self.usualIssueCommand.dropFirst())) } ? Self.usualIssueCommand : nil
    }

    private func sendToClaude(_ details: LinearDetails) {
        let command = project.linear.command ?? knownIssueCommand ?? ""
        sendToClaude(command.isEmpty ? ClaudeMention.issue(details) : ClaudeMention.issue(details.issue, for: command))
    }

    // MARK: The issue of the branch

    private var branchIssue: LinearIssue? { if case .branch(let name)? = model.head { issue(of: name) } else { nil } }
    func issue(of branch: String) -> LinearIssue? { showsIssues ? linear.issue(of: branch) : nil }
    func lookForIssue(of branch: String) { if showsIssues { linear.look(for: branch) } }

    func showBranchIssue() {
        if case .branch(let name)? = model.head { lookForIssue(of: name) }
        let issue = branchIssue
        if let issue {
            issueButton.show(issue.number)
            issueButton.toolTip = "\(issue.title)\nThe issue of this branch"
        }
        showToolbarItem(Self.issueItem, issue != nil)
        issueScreen.issue?.update()
    }

    @objc private func showIssueOfBranch(_ sender: Any?) { if let branchIssue { showIssue(branchIssue.number, branchIssue) } }

    private func askForBranch(for issue: LinearIssue) { askForBranch(at: "HEAD", named: model.head?.title ?? "here", text: issue.branch) }

    // MARK: The key

    /// The user makes it for the app. It goes into the keychain.
    func askForLinearKey(then next: @escaping (ProjectWindowController) -> Void = { _ in }) {
        guard linear.canConnect else { return NSSound.beep() }
        askForSecret("Connect Linear", """
        Make a personal API key in Linear, under Security & access, and paste it here. If you limit what it may do, it needs Read, \u{201C}Create and update issues\u{201D} and \u{201C}Create comments\u{201D}.

        VibeDiff keeps it in your keychain and sends it only to Linear.
        """, name: "API key", link: "Create a Key on linear.app\u{2026}", page: Self.keyPage, button: "Connect") { [linear] window, key in
            Task { [weak window] in
                do {
                    try await linear.connect(with: key)
                    if let window { next(window) }
                } catch { window?.report("Could not connect Linear", (error as? LinearProblem)?.text ?? error.localizedDescription) }
            }
        }
    }

    private func askToDisconnect() {
        ask("Disconnect Linear?", "VibeDiff takes the API key out of your keychain. The key itself stays valid until you delete it in Linear.", button: "Disconnect") { [linear] _ in
            Task { await linear.disconnect() }
        }
    }
}
