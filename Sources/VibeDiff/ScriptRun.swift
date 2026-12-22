import AppKit
import SwiftTerm
import VibeDiffCore

/// One script: its process in a terminal of its own, and the output of the last run.
final class ScriptRun: NSViewController, LocalProcessTerminalViewDelegate {
    enum State: Equatable {
        case starting, running, stopping
        /// nil: ended by a signal.
        case ended(exitCode: Int32?)
        case failed(String)
    }

    /// Seconds between SIGINT and SIGTERM; SIGKILL follows after `ProcessTeardown.gracePeriod`.
    static let patience = 2.0

    /// Where and with what to run, asked before every start: the branch may have changed.
    struct Plan {
        /// A path, or a name to look for.
        let program: String
        let arguments: [String]
        let folder: URL
        let environment: [String: String]
        /// nil for that of the shell.
        var node: String?
    }

    let script: ScriptID
    private let plan: () async -> Result<Plan, Failure>
    struct Failure: Error { let reason: String }
    private var command: String
    private var node: String?
    private(set) var state = State.starting { didSet { if state != oldValue { showState(); onChange() } } }
    var onChange: () -> Void = {}
    private(set) var terminalView: LocalProcessTerminalView?
    private let clipboardGuard = ClipboardGuard()
    private let host = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    let runButton = ActionButton(), stopButton = ActionButton()
    private let endButton = ActionButton("arrow.down.to.line", "Scroll to the End"), clearButton = ActionButton("trash", "Clear")
    /// Again, or for the first time.
    var onRun: () -> Void = {}
    /// Counts starts, so that late news of an earlier process is ignored.
    private var start = 0
    /// The process and group being ended; a restart waits for it.
    private var teardown: ProcessTeardown?
    private var startsAgain = false
    private var isClosed = false
    private(set) var pid: pid_t = 0

    init(script: ScriptID, plan: @escaping () async -> Result<Plan, Failure>) {
        self.script = script
        command = script.isFile || script.isInstall ? script.name : "npm run \(script.name)"
        self.plan = plan
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A process runs, or one is about to start.
    var isActive: Bool {
        switch state {
        case .starting, .running, .stopping: true
        case .ended, .failed: false
        }
    }

    /// Takes the keyboard while there is no terminal to have it.
    private final class RunView: TerminalContainerView {
        var takesKeyboard: () -> Bool = { false }
        override var acceptsFirstResponder: Bool { takesKeyboard() }
    }

    override func loadView() {
        let root = RunView()
        root.takesKeyboard = { [weak self] in self?.terminalView == nil }
        root.onAppearanceChange = { [weak self] in self?.applyColors() }
        host.wantsLayer = true
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        for (button, action) in [(runButton, #selector(runPressed(_:))), (stopButton, #selector(stopPressed(_:))), (endButton, #selector(scrollToEnd(_:))), (clearButton, #selector(clear(_:)))] {
            button.target = self
            button.action = action
        }
        let tools = NSStackView(views: [runButton, stopButton, endButton, clearButton]), line = NSBox()
        tools.orientation = .vertical
        tools.spacing = 8
        tools.setCustomSpacing(16, after: stopButton)
        line.boxType = .separator
        for view in [tools, line, host, statusLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: root.topAnchor),
            tools.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            tools.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            tools.widthAnchor.constraint(equalToConstant: ActionButton.size),
            line.leadingAnchor.constraint(equalTo: tools.trailingAnchor, constant: 4),
            line.topAnchor.constraint(equalTo: root.topAnchor),
            line.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            line.widthAnchor.constraint(equalToConstant: 1),
            host.leadingAnchor.constraint(equalTo: line.trailingAnchor),
            host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -4),
            statusLabel.leadingAnchor.constraint(equalTo: line.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            statusLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -5),
        ])
        view = root
        showState()
    }

    private func applyColors() {
        if let terminalView { TerminalViewController.applyColors(to: terminalView, host: host, appearance: view.effectiveAppearance) }
    }

    // MARK: Starting and ending

    func launch() {
        guard !isClosed else { return }
        start += 1
        let current = start
        state = .starting
        Task { [weak self, plan] in
            let plan = await plan()
            self?.launch(current, plan)
        }
    }

    private func launch(_ current: Int, _ result: Result<Plan, Failure>) {
        // Stopped or closed while the plan was made.
        guard current == start, state == .starting, !isClosed else { return }
        let plan: Plan
        switch result {
        case .success(let made): plan = made
        case .failure(let failure): return state = .failed(failure.reason)
        }
        // A shell script by its name alone, not with what its first line says.
        if !script.isFile { command = ([plan.program] + plan.arguments).joined(separator: " ") }
        node = plan.node
        let isPath = plan.program.hasPrefix("/")
        guard let executable = isPath ? FileManager.default.isExecutableFile(atPath: plan.program) ? URL(fileURLWithPath: plan.program) : nil
            : LoginEnvironment.executable(named: plan.program, path: plan.environment["PATH"]) else {
            LoginEnvironmentCache.forget()
            state = .failed("\(plan.program) was not found\(isPath ? "" : " on your shell's PATH").")
            return
        }
        guard (try? plan.folder.checkResourceIsReachable()) == true else {
            state = .failed("The folder \(script.folder) is gone.")
            return
        }
        loadViewIfNeeded()
        let hadFocus = hasFocus
        terminalView?.removeFromSuperview()
        let terminal = TerminalViewController.makeTerminal(in: host, delegate: clipboardGuard, folder: plan.folder)
        terminal.processDelegate = self
        terminalView = terminal
        applyColors()
        view.layoutSubtreeIfNeeded()
        state = .running
        // No shell in between: a script's name is an argument, never part of a command.
        terminal.startProcess(executable: executable.path, args: plan.arguments,
                              environment: ShellEnvironment.make(from: plan.environment).map { "\($0.key)=\($0.value)" },
                              currentDirectory: plan.folder.path)
        pid = terminal.process?.shellPid ?? 0
        if hadFocus { focus() }
    }

    private var hasFocus: Bool {
        guard let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    /// SIGINT, as Control-C would send; asked again, SIGKILL.
    func stop() {
        startsAgain = false
        end()
    }

    /// Starts again as soon as the old processes are gone: they may hold a port.
    func restart() {
        guard isActive else { return launch() }
        startsAgain = true
        if state != .stopping { end() }
    }

    private func end() {
        switch state {
        case .starting:
            start += 1
            finished(.ended(exitCode: nil))
        case .running:
            guard let process = processes() else { return finished(.ended(exitCode: nil)) }
            state = .stopping
            teardown = process
            if let group = process.group, !LiveProcesses.members(of: group).isEmpty { killpg(group, SIGINT) }
            ProcessTeardown.finishLater([process])
            waitForTheEnd(of: process)
        case .stopping:
            teardown?.forceKill()
        case .ended, .failed: break
        }
    }

    private func waitForTheEnd(of process: ProcessTeardown) {
        Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(process.patience + ProcessTeardown.gracePeriod + 2)
            while process.isAlive, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            guard let self, state == .stopping else { return }
            teardown = nil
            start += 1
            finished(.ended(exitCode: nil))
        }
    }

    private func finished(_ result: State) {
        let again = startsAgain
        startsAgain = false
        if again, !isClosed { launch() } else { state = result }
    }

    /// The terminal's child leads a session and a group of its own.
    private func processes() -> ProcessTeardown? {
        guard let process = terminalView?.process, process.running, process.shellPid > 1 else { return nil }
        return ProcessTeardown(shell: process.shellPid, group: process.shellPid, signal: SIGTERM, patience: Self.patience)
    }

    /// Gives up the terminal; the caller finishes the returned processes.
    func shutdown() -> ProcessTeardown? {
        isClosed = true
        start += 1
        let left = processes()
        if state == .running, let group = left?.group, !LiveProcesses.members(of: group).isEmpty { killpg(group, SIGINT) }
        terminalView?.processDelegate = nil
        terminalView?.removeFromSuperview()
        if let ending = teardown ?? left { Self.keep(terminalView, until: ending) }
        terminalView = nil
        // One that is being stopped already has its timers.
        return state == .stopping ? nil : left
    }

    /// The terminal library ends a process at once when its view goes, which would cut short what the script does after SIGINT.
    private static func keep(_ terminal: LocalProcessTerminalView?, until process: ProcessTeardown) {
        Task {
            let deadline = ContinuousClock.now + .seconds(process.patience + ProcessTeardown.gracePeriod + 1)
            while process.isAlive, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            withExtendedLifetime(terminal) {}
        }
    }

    /// What a closed run leaves to end; a new one of the same script waits for it.
    var ending: ProcessTeardown? { teardown ?? processes() }

    // MARK: The terminal

    @objc private func runPressed(_ sender: Any?) { onRun() }
    @objc private func stopPressed(_ sender: Any?) { stop() }
    @objc private func scrollToEnd(_ sender: Any?) { terminalView?.scroll(toPosition: 1) }

    @objc private func clear(_ sender: Any?) {
        terminalView?.feed(text: "\u{1B}[H\u{1B}[2J")
        terminalView?.clearScrollback()
    }

    private func showState() {
        runButton.show(isActive ? "arrow.clockwise" : "play.fill", isActive ? "Restart" : "Run Again", shortcut: Shortcuts.shared.text(#selector(ProjectWindowController.runScript(_:))), color: .systemGreen)
        stopButton.show("stop.fill", state == .stopping ? "End It Now" : "Stop", shortcut: Shortcuts.shared.text(#selector(ProjectWindowController.stopScript(_:))), color: .systemRed)
        stopButton.isEnabled = isActive
        statusLabel.stringValue = switch state {
        case .starting: "Starting \(command)\u{2026}"
        case .running: command + (node.map { "  \u{00B7}  Node.js \($0)" } ?? "")
        case .stopping: "Stopping\u{2026}"
        case .ended(exitCode: 0): "Finished."
        case .ended(exitCode: let code?): "Ended with exit code \(code)."
        case .ended(exitCode: nil): "Stopped."
        case .failed(let reason): reason
        }
        let isProblem = switch state {
        case .failed: true
        case .ended(exitCode: let code?): code != 0
        default: false
        }
        statusLabel.textColor = isProblem ? .systemRed : .secondaryLabelColor
        statusLabel.toolTip = statusLabel.stringValue
    }

    var status: String { statusLabel.stringValue }

    func focus() { view.window?.makeFirstResponder(terminalView ?? view) }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        // While stopping, the end is when the whole group is gone.
        guard source === terminalView, state == .running else { return }
        // What it left running in its group ends with it, as when a terminal closes.
        ProcessTeardown.finishLater([ProcessTeardown(shell: 0, group: pid, signal: SIGHUP, patience: 0)])
        finished(.ended(exitCode: exitCode))
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard source === terminalView, state == .running else { return }
        state = .failed("The script could not start: \(TerminalViewController.reason(error))")
    }
}
