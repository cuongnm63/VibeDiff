import AppKit
import VibeDiffCore

/// Below the code: a tab per terminal, script and git history, in the order they were opened.
final class BottomPanelViewController: NSViewController {
    private let runner: ScriptRunner
    private let makeTerminal: (String?) -> TerminalViewController
    private(set) var tabs: [NSViewController] = []
    private(set) var shown: NSViewController?
    /// The terminal that was shown last, or the one that opens next: its shell starts when it is shown.
    private(set) var terminal: TerminalViewController
    private var terminalCount = 0
    /// The last tab was closed, or the button that hides the panel was clicked.
    var onHide: () -> Void = {}
    /// The last tab had the keyboard when it was closed.
    var onLostKeyboard: () -> Void = {}
    /// The shown tab changed.
    var onChange: () -> Void = {}
    private let container = NSView()
    private lazy var hideButton: NSButton = {
        let button = IconButton("chevron.down", "Hide")
        button.target = self
        button.action = #selector(hide(_:))
        button.toolTip = "Hide the panel; terminals and scripts go on"
        return button
    }()
    private(set) lazy var bar = TabBar(addTitle: "New Terminal", label: "Terminals and scripts", trailing: hideButton)

    init(runner: ScriptRunner, makeTerminal: @escaping (String?) -> TerminalViewController) {
        self.runner = runner
        self.makeTerminal = makeTerminal
        terminal = makeTerminal(nil)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var terminals: [TerminalViewController] { tabs.compactMap { $0 as? TerminalViewController } }
    var histories: [GitLogViewController] { tabs.compactMap { $0 as? GitLogViewController } }
    var isGitLogShown: Bool { (shown as? GitLogViewController)?.scope == nil && shown is GitLogViewController }
    var isTerminalShown: Bool { shown is TerminalViewController }

    override func loadView() {
        let root = NSView()
        bar.onAdd = { [weak self] in self?.openTerminal() }
        bar.onChoose = { [weak self] id in
            guard let self, let tab = tab(id) else { return }
            show(tab)
            focus()
        }
        bar.onClose = { [weak self] id in if let self, let tab = tab(id) { askAndClose(tab) } }
        // What still works stays.
        bar.onCloseOthers = { [weak self] id in
            guard let self, let tab = tab(id) else { return }
            for other in tabs where other !== tab && (other as? TerminalViewController)?.hasRunningCommand != true && (other as? ScriptRun)?.isActive != true { close(other) }
            show(tab)
        }
        for view in [bar, container] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: bar.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        place()
    }

    private func tab(_ id: ObjectIdentifier) -> NSViewController? { tabs.first { ObjectIdentifier($0) == id } }

    // MARK: Tabs

    /// A new terminal in a tab of its own, with the keyboard; `command` is typed into it.
    func openTerminal(command: String? = nil) {
        if command != nil || terminals.contains(where: { $0 === terminal }) { terminal = makeTerminal(command) }
        showTerminal()
        focus()
    }

    /// The terminal that was shown last; the first time, a new one.
    func showTerminal() {
        if !tabs.contains(where: { $0 === terminal }) {
            terminalCount += 1
            terminal.title = terminalCount == 1 ? "Terminal" : "Terminal \(terminalCount)"
            tabs.append(terminal)
        }
        show(terminal)
    }

    func show(_ tab: NSViewController) {
        if tab is GitLogViewController, !tabs.contains(where: { $0 === tab }) { tabs.append(tab) }
        shown = tab
        place()
        if let terminal = tab as? TerminalViewController {
            self.terminal = terminal
            terminal.startShell()
        } else if let run = tab as? ScriptRun {
            runner.choose(run.script)
        }
        onChange()
    }

    /// Called after every change of the scripts.
    func update() {
        let gone = tabs.filter { tab in (tab as? ScriptRun).map { run in !runner.runs.contains { $0 === run } } ?? false }
        gone.forEach(remove)
        for run in runner.runs where !tabs.contains(where: { $0 === run }) { tabs.append(run) }
        place()
    }

    private func askAndClose(_ tab: NSViewController) {
        if let terminal = tab as? TerminalViewController, terminal.hasRunningCommand {
            askToClose(terminal.title ?? "Terminal", "A command is still running in it. Closing the terminal stops it.") { [weak self] in self?.close(terminal) }
        } else if let run = tab as? ScriptRun, run.isActive {
            askToClose(runner.title(run.script), "The script is still running. Closing the tab stops it.") { [weak self] in self?.close(run) }
        } else {
            close(tab)
        }
    }

    func closeShown() -> Bool {
        guard let shown else { return false }
        askAndClose(shown)
        return true
    }

    func step(_ offset: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === shown }) else { return }
        show(tabs[(index + offset + tabs.count) % tabs.count])
        focus()
    }

    private func close(_ tab: NSViewController) {
        let hadFocus = hasFocus
        if let run = tab as? ScriptRun {
            runner.close(run)
        } else if let closed = tab as? TerminalViewController {
            ProcessTeardown.finishLater([closed.shutdown()].compactMap { $0 })
            remove(closed)
            if terminal === closed { terminal = terminals.last ?? makeTerminal(nil) }
            place()
        } else {
            (tab as? GitLogViewController)?.stop()
            remove(tab)
            place()
        }
        if hadFocus { if shown == nil { onLostKeyboard() } else { focus() } }
    }

    /// The neighbour takes the place of the shown tab; without one the panel hides.
    private func remove(_ tab: NSViewController) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        drop(tab)
        guard shown === tab else { return }
        shown = nil
        if tabs.isEmpty {
            onHide()
            onChange()
        } else {
            show(tabs[min(index, tabs.count - 1)])
        }
    }

    private func place() {
        guard isViewLoaded else { return }
        bar.show(tabs.map { tab in
            let id = ObjectIdentifier(tab)
            guard let run = tab as? ScriptRun else { return .init(id: id, title: tab.title ?? "Terminal") }
            let status: TabBar.Status = switch run.state {
            case .starting, .running, .stopping: .active
            case .failed: .failed
            case .ended(exitCode: let code): (code ?? 0) == 0 ? .idle : .failed
            }
            return .init(id: id, title: runner.title(run.script), status: status, toolTip: run.status)
        }, shown: shown.map { ObjectIdentifier($0) })
        showOnly(shown, in: container)
    }

    func focus() {
        switch shown {
        case let terminal as TerminalViewController: terminal.focus()
        case let run as ScriptRun: run.focus()
        default: (shown as? GitLogViewController)?.focus()
        }
    }

    var hasFocus: Bool {
        guard isViewLoaded, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    var hasRunningCommand: Bool { terminals.contains(where: \.hasRunningCommand) }

    func shutdown() -> [ProcessTeardown] { terminals.compactMap { $0.shutdown() } }

    @objc private func hide(_ sender: Any?) { onHide() }
}
