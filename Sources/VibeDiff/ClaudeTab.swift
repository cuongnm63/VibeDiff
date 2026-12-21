import AppKit
import os
import SwiftTerm
import VibeDiffCore

/// One chat: Claude Code in its own terminal window, run in the project with one account, which it keeps.
/// It starts when the tab is first shown in an open pane; below it, the account and the plan usage.
final class ClaudeTab: NSViewController, LocalProcessTerminalViewDelegate {
    var account: ClaudeAccount?
    private(set) var session: ClaudeLaunch.Session
    private let launcher: ClaudeLaunch.Launcher
    private(set) var terminalView: LocalProcessTerminalView?
    private let clipboardGuard = ClipboardGuard()
    private let host = NSView()
    private let bar = NSStackView()
    private let barLabel = NSTextField(labelWithString: "")
    private let footer = NSView()
    let accountButton = HeaderButton(icon: .symbol("person.crop.circle"), label: "Claude account", fontSize: 11.5, inset: 5)
    let usageButton = UsageButton()
    var onAccount: (() -> Void)?
    var onUsage: (() -> Void)?
    /// The title, the run or the account changed.
    var onChange: (() -> Void)?

    private var mayStart = false
    private(set) var hasStarted = false
    private var isShutDown = false
    /// What was put in before Claude Code could take it.
    private var waiting: [String] = []
    private var isReady = false
    private(set) var isRunning = false
    private(set) var problem: String?
    /// What Claude Code calls the conversation, in the terminal's title.
    private(set) var conversationTitle = ""

    init(account: ClaudeAccount?, session: ClaudeLaunch.Session = .new, launcher: @escaping ClaudeLaunch.Launcher) {
        self.account = account
        self.session = session
        self.launcher = launcher
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = TerminalContainerView()
        root.onAppearanceChange = { [weak self] in self?.applyColors() }
        host.wantsLayer = true

        barLabel.lineBreakMode = .byTruncatingTail
        barLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        barLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let again = NSButton(title: "Start Again", target: self, action: #selector(startAgain(_:)))
        bar.orientation = .horizontal
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        bar.addArrangedSubview(barLabel)
        bar.addArrangedSubview(again)
        bar.isHidden = true

        accountButton.toolTip = "The Claude account of this chat; choose another one for the project"
        accountButton.target = self
        accountButton.action = #selector(accountPressed(_:))
        usageButton.target = self
        usageButton.action = #selector(usagePressed(_:))
        for button in [accountButton, usageButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(button)
        }
        NSLayoutConstraint.activate([
            accountButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 8),
            accountButton.topAnchor.constraint(equalTo: footer.topAnchor, constant: 4),
            accountButton.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -5),
            accountButton.heightAnchor.constraint(equalToConstant: 20),
            usageButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            usageButton.centerYAnchor.constraint(equalTo: accountButton.centerYAnchor),
            usageButton.leadingAnchor.constraint(greaterThanOrEqualTo: accountButton.trailingAnchor, constant: 8),
        ])

        let stack = NSStackView(views: [host, bar, footer])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.setContentHuggingPriority(.defaultLow, for: .vertical)
        host.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .vertical)
        host.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        installTerminalView()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let usage = usageButton.isHidden ? 0 : usageButton.intrinsicContentSize.width + 8
        accountButton.widestName = max(40, view.bounds.width - 2 * ChatTheme.margin - usage - 60)
        startIfPossible()
    }

    func showStatus(account: String, usage: PlanUsage?) {
        accountButton.show(account)
        usageButton.show(usage)
        view.needsLayout = true
    }

    private func installTerminalView() {
        let terminal = TerminalViewController.makeTerminal(in: host, delegate: clipboardGuard, folder: URL(fileURLWithPath: "/"))
        terminal.processDelegate = self
        terminalView = terminal
        applyColors()
    }

    private func applyColors() {
        guard let terminalView else { return }
        TerminalViewController.applyColors(to: terminalView, host: host, appearance: view.effectiveAppearance)
    }

    var hasFocus: Bool {
        guard isViewLoaded, let terminalView, !terminalView.isHiddenOrHasHiddenAncestor, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder === terminalView || responder.isDescendant(of: terminalView)
    }

    func focus() {
        guard isViewLoaded, let terminalView, !terminalView.isHiddenOrHasHiddenAncestor else { return }
        view.window?.makeFirstResponder(terminalView)
    }

    // MARK: Running

    /// Once the pane is open; Claude Code draws for the size it starts with.
    func startIfNeeded() {
        mayStart = true
        startIfPossible()
    }

    /// Before the first start only: a running conversation stays what it is.
    func continueLast() {
        guard !hasStarted else { return }
        session = .continueLast
    }

    private func startIfPossible() {
        guard mayStart, !hasStarted, !isShutDown, isViewLoaded, view.window != nil, view.bounds.width >= 100, terminalView != nil else { return }
        hasStarted = true
        start()
    }

    private func start() {
        let session = session, account = account
        Task { [weak self, launcher] in
            let result = await launcher(session)
            guard let self, !isShutDown, let terminalView else { return }
            switch result {
            case .success(let launch):
                let launch = launch.using(account)
                (terminalView as? ProjectTerminalView)?.folder = launch.folder
                isReady = false
                terminalView.setProcessOutputHandler(Self.firstOutputHandler { [weak self] in self?.becameReady() })
                // The login environment comes without a terminal; the user's own CLAUDE_CODE_* settings stay.
                var environment = launch.environment
                environment["TERM"] = "xterm-256color"
                environment["COLORTERM"] = "truecolor"
                if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
                terminalView.startProcess(executable: launch.executable.path, args: launch.arguments,
                                          environment: environment.map { "\($0.key)=\($0.value)" },
                                          execName: "claude", currentDirectory: launch.folder.path)
                isRunning = true
                problem = nil
            case .failure:
                fail("Claude Code was not found. Install it, or check that your shell\u{2019}s PATH includes it.")
            }
            onChange?()
        }
    }

    private nonisolated static func firstOutputHandler(_ onFirst: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
        let fired = OSAllocatedUnfairLock(initialState: false)
        return {
            let first = fired.withLock { state -> Bool in
                defer { state = true }
                return !state
            }
            if first { DispatchQueue.main.async { MainActor.assumeIsolated { onFirst() } } }
        }
    }

    /// Its input is drawn a moment after the first output.
    private func becameReady() {
        terminalView?.setProcessOutputHandler(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, isRunning else { return }
            isReady = true
            waiting.forEach(type)
            waiting = []
        }
    }

    /// Into the input, as a paste: a line break does not send it.
    func paste(_ text: String) {
        if isReady { type(text) } else { waiting.append(text) }
    }

    /// Claude Code turns on bracketed paste, so several lines stay in the input.
    private func type(_ text: String) {
        guard let terminalView else { return }
        terminalView.send(txt: text.contains("\n") ? "\u{1B}[200~" + text + "\u{1B}[201~" : text)
    }

    @objc private func startAgain(_ sender: Any?) {
        bar.isHidden = true
        terminalView?.removeFromSuperview()
        terminalView = nil
        installTerminalView()
        // The conversation it had goes on.
        session = .continueLast
        start()
        focus()
    }

    private func fail(_ message: String) {
        problem = message
        isRunning = false
        barLabel.stringValue = message
        bar.isHidden = false
    }

    /// Releases the terminal; the caller hangs up Claude Code with the teardown, and escalates for what survives.
    func shutdown() -> [ProcessTeardown] {
        isShutDown = true
        guard let terminalView else { return [] }
        var teardowns: [ProcessTeardown] = []
        if let process = terminalView.process, process.running, process.shellPid > 1 {
            var group = process.shellPid
            if case .success(.some(let descriptor)) = process.duplicatePrimaryDescriptor() {
                let foreground = tcgetpgrp(descriptor)
                if foreground > 0 { group = foreground }
                close(descriptor)
            }
            teardowns.append(ProcessTeardown(shell: process.shellPid, group: group == process.shellPid ? nil : group, signal: SIGHUP, patience: 0))
        }
        terminalView.terminate()
        terminalView.processDelegate = nil
        terminalView.setProcessOutputHandler(nil)
        terminalView.removeFromSuperview()
        self.terminalView = nil
        isRunning = false
        return teardowns
    }

    @objc private func accountPressed(_ sender: Any?) { onAccount?() }
    @objc private func usagePressed(_ sender: Any?) { onUsage?() }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        // Claude Code puts a mark before the name of the conversation.
        let name = String(title.drop { !$0.isLetter && !$0.isNumber }).trimmingCharacters(in: .whitespaces)
        guard name != conversationTitle else { return }
        conversationTitle = name
        onChange?()
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !isShutDown, source === terminalView else { return }
        fail(exitCode == 0 ? "Claude Code has ended." : exitCode.map { "Claude Code ended with code \($0)." } ?? "Claude Code was stopped by a signal.")
        onChange?()
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard !isShutDown, source === terminalView else { return }
        fail("Claude Code could not start: \(TerminalViewController.reason(error))")
        onChange?()
    }
}
