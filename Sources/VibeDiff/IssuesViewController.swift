import AppKit
import VibeDiffCore

/// The open issues that are assigned to the user, in groups by their state that close.
final class IssuesViewController: NSViewController, SidebarList {
    enum Row: Equatable {
        case group(LinearState, count: Int, isOpen: Bool), issue(LinearInbox.Entry, isOpen: Bool)
        var entry: LinearInbox.Entry? { if case .issue(let entry, _) = self { entry } else { nil } }
        var issue: LinearIssue? { entry?.issue }
    }

    private let monitor: LinearMonitor
    let frame = ListFrame("Issues")
    let moreButton = IconButton("ellipsis", "Connection", size: 22, pointSize: 13)
    private(set) var rows: [Row] = []
    private var closed: Set<String> = []
    /// The issues whose parts are hidden, by `id`.
    private var closedIssues: Set<String> = []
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
            return [.group(group.state, count: group.issues.count, isOpen: isOpen)] + (isOpen ? open(group.entries) : [])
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

    private func open(_ entries: [LinearInbox.Entry]) -> [Row] {
        var hidden = Int.max
        return entries.compactMap { entry in
            guard entry.depth < hidden else { return nil }
            let isOpen = !closedIssues.contains(entry.issue.id)
            hidden = isOpen || entry.partCount == 0 ? .max : entry.depth + 1
            return .issue(entry, isOpen: isOpen)
        }
    }

    /// Shows or hides the parts of an issue.
    func setOpen(_ isOpen: Bool, _ index: Int) -> Bool {
        guard rows.indices.contains(index), case .issue(let entry, let wasOpen) = rows[index], entry.partCount > 0, isOpen != wasOpen else { return false }
        if isOpen { closedIssues.remove(entry.issue.id) } else { closedIssues.insert(entry.issue.id) }
        update()
        return true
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
    @objc private func clicked(_ sender: Any?) {
        let index = frame.table.clickedRow
        if rows.indices.contains(index), case .issue(let entry, let isOpen) = rows[index], let event = NSApp.currentEvent,
           frame.table.convert(event.locationInWindow, from: nil).x < IssueCell.arrow(entry.depth) + 7, setOpen(!isOpen, index) { return }
        activate(index)
    }

    func activate(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        switch rows[index] {
        case .group(let state, _, _):
            if closed.remove(state.name) == nil { closed.insert(state.name) }
            update()
        case .issue(let entry, _): onOpen(entry.issue)
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        if [123, 124].contains(event.keyCode) { return setOpen(event.keyCode == 124, frame.table.selectedRow) }
        guard [36, 76, 49].contains(event.keyCode), frame.table.selectedRow >= 0 else { return false }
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
    private static let step: CGFloat = 20
    /// The list is narrow: deeper ones stand no further to the right.
    private static func inset(_ depth: Int) -> CGFloat { CGFloat(min(depth, 4)) * step }
    /// Where the arrow of one with parts is.
    static func arrow(_ depth: Int) -> CGFloat { 14 + inset(depth) }

    private func describe() {
        needsDisplay = true
        switch row {
        case .group(let state, let count, _): setAccessibilityLabel("\(state.name), \(count)")
        case .issue(let entry, _):
            let issue = entry.issue
            toolTip = ([issue.title, "\(issue.number), \(issue.state.name), \(issue.priorityName)"] + (issue.parent.map { ["Sub-issue of \($0.number) \($0.title)"] } ?? []) + (issue.labels.isEmpty ? [] : [issue.labels.map(\.name).joined(separator: ", ")])).joined(separator: "\n")
            setAccessibilityLabel("\(issue.title), \(issue.number), \(issue.state.name), \(issue.priorityName)")
        case nil: break
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    override func draw(_ dirtyRect: NSRect) {
        switch row {
        case .group(let state, let count, let isOpen): draw(group: state.name, icon: IssueLook.icon(state), count, isOpen)
        case .issue(let entry, let isOpen): draw(entry, isOpen)
        case nil: break
        }
    }

    /// The title and how long ago it changed; below, how much it matters, its number, its project and the dots of its labels.
    private func draw(_ entry: LinearInbox.Entry, _ isOpen: Bool) {
        let issue = entry.issue, inset = Self.inset(entry.depth), first: CGFloat = 17, second: CGFloat = 39, left = 45 + inset, right = bounds.maxX - 14
        NSColor.separatorColor.setFill()
        for level in 0..<Int(inset / Self.step) { NSRect(x: 27.5 + CGFloat(level) * Self.step, y: 0, width: 1, height: bounds.height).fill() }
        if entry.partCount > 0 { draw(ReviewLook.symbol(isOpen ? "chevron.down" : "chevron.right", .secondaryLabelColor, size: 8, weight: .semibold), center: NSPoint(x: Self.arrow(entry.depth), y: first)) }
        draw(IssueLook.priority(issue.priority), center: NSPoint(x: 28 + inset, y: first))
        draw(title: issue.title, age: issue.updated, x: left, right: right, middle: first)
        let dots = issue.labels.prefix(4)
        for (index, label) in dots.enumerated() { draw(IssueLook.dot(label), center: NSPoint(x: right - 5 - CGFloat(dots.count - 1 - index) * 12, y: second)) }
        var x = left
        if entry.depth > 0 {
            // Its group is that of its parent.
            draw(IssueLook.icon(issue.state, size: 12), center: NSPoint(x: left + 6, y: second))
            x += 18
        }
        // Below its parent both would only repeat what stands there.
        let place = entry.depth > 0 ? nil : issue.parent.map { "\u{2039} \($0.title)" } ?? issue.project?.name
        let hidden = entry.partCount > 0 && !isOpen ? "\(entry.partCount) sub-issue\(entry.partCount == 1 ? "" : "s")" : nil
        draw([issue.number, hidden, place].compactMap(\.self).joined(separator: "  \u{00B7}  "), .systemFont(ofSize: 13), .secondaryLabelColor, x: x, middle: second, width: right - CGFloat(dots.count) * 12 - 8 - x)
    }
}
