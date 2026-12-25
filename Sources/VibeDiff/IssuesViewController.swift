import AppKit
import VibeDiffCore

/// The open issues that are assigned to the user, in groups by their state that close.
final class IssuesViewController: NSViewController, SidebarList {
    enum Row: Equatable {
        case group(LinearState, count: Int, isOpen: Bool), issue(LinearIssue)
        var issue: LinearIssue? { if case .issue(let issue) = self { issue } else { nil } }
    }

    private let monitor: LinearMonitor
    let frame = ListFrame("Issues")
    let moreButton = IconButton("ellipsis", "Connection", size: 22, pointSize: 13)
    private(set) var rows: [Row] = []
    private var closed: Set<String> = []
    private var isApplying = false
    /// The number of the one beside it.
    var shown: String? { didSet { if shown != oldValue { select() } } }
    /// Only their issues are listed; none means all.
    var projects: [LinearProject] = [] { didSet { if projects != oldValue { update() } } }
    var onOpen: (LinearIssue) -> Void = { _ in }
    var onConnect: () -> Void = {}
    var onDisconnect: () -> Void = {}
    var onSettings: () -> Void = {}
    private var clock: Timer?

    init(monitor: LinearMonitor) {
        self.monitor = monitor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        for (button, action) in [(frame.refreshButton, #selector(refresh(_:))), (moreButton, #selector(showMore(_:))), (frame.actionButton, #selector(act(_:)))] as [(NSButton, Selector)] {
            button.target = self
            button.action = action
        }
        frame.buttons.insertArrangedSubview(moreButton, at: 0)
        frame.refreshButton.toolTip = "Ask Linear now"
        frame.table.setAccessibilityLabel("Issues")
        frame.table.dataSource = self
        frame.table.delegate = self
        frame.table.target = self
        frame.table.action = #selector(clicked(_:))
        frame.table.onKey = { [weak self] in self?.handle($0) ?? false }
        frame.table.onMenu = { [weak self] index in self.flatMap { $0.rows.indices.contains(index) ? $0.rows[index].issue : nil }.map { MenuAction.menu(Self.actions(for: $0)) } }
        view = frame
        update()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // The ages grow also while nothing else changes.
        clock = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame.redrawCells() }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        clock?.invalidate()
        clock = nil
    }

    static func actions(for issue: LinearIssue) -> [MenuAction] {
        [
            MenuAction("Open in Linear") { IssueViewController.open(issue.url) },
            MenuAction("Copy Link") { IssueViewController.copy(issue.url.absoluteString) },
            MenuAction("Copy Number") { IssueViewController.copy(issue.number) },
            MenuAction("Copy Branch Name") { IssueViewController.copy(issue.branch) },
        ]
    }

    func update() {
        guard isViewLoaded else { return }
        let inbox = monitor.inbox, problem = monitor.problem, isConnected = monitor.isConnected, names = LinearSettings(projects: projects).names
        let new = (inbox?.groups(of: LinearSettings(projects: projects).ids) ?? []).flatMap { group in
            let isOpen = !closed.contains(group.state.name)
            return [.group(group.state, count: group.issues.count, isOpen: isOpen)] + (isOpen ? group.issues.map(Row.issue) : [])
        }
        frame.note = new.isEmpty ? nil : problem.map { "Not up to date. " + $0.text }
        frame.messageLabel.isHidden = !new.isEmpty
        frame.messageLabel.stringValue = !isConnected ? "Your issues in Linear, beside the code.\n\nStart a branch for one, send it to Claude, change its state or comment on it."
            : problem?.text ?? (inbox == nil ? "Loading\u{2026}" : names.map { "No open issue of \($0) is assigned to you." } ?? "No open issue is assigned to you.")
        frame.actionButton.title = !isConnected ? "Connect Linear\u{2026}" : problem == .notLoggedIn ? "New API Key\u{2026}" : "Try Again"
        frame.actionButton.isHidden = !new.isEmpty || isConnected && problem == nil
        for button in [moreButton, frame.refreshButton] { button.isHidden = !isConnected }
        moreButton.toolTip = inbox.map { "\($0.workspace), as \($0.viewer)" + (names.map { "\nOnly issues of \($0)" } ?? "") } ?? "Connection"
        guard new != rows else { return }
        frame.keepingPlace {
            rows = new
            isApplying = true
            frame.table.reloadData()
            isApplying = false
            select()
        }
    }

    func focus() { view.window?.makeFirstResponder(frame.table) }

    private func select() {
        guard isViewLoaded else { return }
        isApplying = true
        defer { isApplying = false }
        let row = shown.flatMap { number in rows.firstIndex { $0.issue?.number == number } }
        frame.table.selectRowIndexes(row.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    }

    func moreMenu() -> NSMenu {
        MenuAction.menu([
            MenuAction("Choose Projects\u{2026}") { [weak self] in self?.onSettings() },
            MenuAction("New API Key\u{2026}") { [weak self] in self?.onConnect() },
            MenuAction("Disconnect Linear\u{2026}") { [weak self] in self?.onDisconnect() },
        ])
    }

    @objc private func showMore(_ sender: NSButton) { moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 4 : -4), in: sender) }
    @objc private func refresh(_ sender: Any?) { monitor.refresh() }
    @objc private func act(_ sender: Any?) { if !monitor.isConnected || monitor.problem == .notLoggedIn { onConnect() } else { monitor.refresh() } }
    @objc private func clicked(_ sender: Any?) { activate(frame.table.clickedRow) }

    func activate(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        switch rows[index] {
        case .group(let state, _, _):
            if closed.remove(state.name) == nil { closed.insert(state.name) }
            update()
        case .issue(let issue): onOpen(issue)
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, [36, 76, 49].contains(event.keyCode), frame.table.selectedRow >= 0 else { return false }
        activate(frame.table.selectedRow)
        return true
    }
}

extension IssuesViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].issue == nil ? 34 : 56 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].issue != nil }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ReviewRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = IssueCell()
        cell.row = rows[row]
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = frame.table.selectedRow
        guard !isApplying, NSApp.currentEvent?.type != .leftMouseDown, NSApp.currentEvent?.type != .leftMouseUp, rows.indices.contains(row), let issue = rows[row].issue else { return }
        onOpen(issue)
    }
}

private final class IssueCell: ListCell {
    var row: IssuesViewController.Row? { didSet { describe() } }

    private func describe() {
        needsDisplay = true
        switch row {
        case .group(let state, let count, _): setAccessibilityLabel("\(state.name), \(count)")
        case .issue(let issue):
            toolTip = ([issue.title, "\(issue.number), \(issue.state.name), \(issue.priorityName)"] + (issue.labels.isEmpty ? [] : [issue.labels.map(\.name).joined(separator: ", ")])).joined(separator: "\n")
            setAccessibilityLabel("\(issue.title), \(issue.number), \(issue.state.name), \(issue.priorityName)")
        case nil: break
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    override func draw(_ dirtyRect: NSRect) {
        switch row {
        case .group(let state, let count, let isOpen): draw(group: state.name, icon: IssueLook.icon(state), count, isOpen)
        case .issue(let issue): draw(issue)
        case nil: break
        }
    }

    /// The title and how long ago it changed; below, how much it matters, its number, its project and the dots of its labels.
    private func draw(_ issue: LinearIssue) {
        let first: CGFloat = 17, second: CGFloat = 39, left: CGFloat = 40, right = bounds.maxX - 14
        draw(IssueLook.priority(issue.priority), center: NSPoint(x: 23, y: first))
        draw(title: issue.title, age: issue.updated, x: left, right: right, middle: first)
        let dots = issue.labels.prefix(4)
        for (index, label) in dots.enumerated() { draw(IssueLook.dot(label), center: NSPoint(x: right - 5 - CGFloat(dots.count - 1 - index) * 12, y: second)) }
        draw([issue.number, issue.project?.name].compactMap(\.self).joined(separator: "  \u{00B7}  "), .systemFont(ofSize: 13), .secondaryLabelColor, x: left, middle: second, width: right - CGFloat(dots.count) * 12 - 8 - left)
    }
}
