import AppKit
import VibeDiffCore

/// The pull requests that wait for the user, those they reviewed and their own, as in Linear: two lines each, in groups that close.
final class ReviewsViewController: NSViewController, SidebarList {
    enum Row: Equatable {
        case group(ReviewInbox.Group, count: Int, isOpen: Bool)
        /// `place`: the repository, when it is not that of the project.
        case pull(PullRequest, ReviewInbox.Group, place: String?)

        var pull: PullRequest? { if case .pull(let pull, _, _) = self { pull } else { nil } }
    }

    var monitor: ReviewMonitor {
        didSet {
            guard monitor !== oldValue else { return }
            describe()
            update()
        }
    }
    /// false: nobody knows yet where they are.
    var isReady = false
    let table = TreeTable()
    private let scroll = NSScrollView()
    let titleLabel = NSTextField(labelWithString: "Pull Requests")
    let refreshButton = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")!, target: nil, action: nil)
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// Above the list, while an older one can still be shown.
    let noteLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)
    private(set) var rows: [Row] = []
    /// What was merged or closed is of little use.
    private var closed: Set<ReviewInbox.Group> = []
    private var isApplying = false
    /// `owner/name` of the project in this window: those of others say where they are from, and come last.
    var ownRepositories: [String] = [] { didSet { if ownRepositories != oldValue { update() } } }
    var shown: PullRequestID? { didSet { if shown != oldValue { select() } } }
    var onOpen: (PullRequest) -> Void = { _ in }
    var onLogIn: () -> Void = {}
    private var clock: Timer?

    init(monitor: ReviewMonitor) {
        self.monitor = monitor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        refreshButton.isBordered = false
        refreshButton.refusesFirstResponder = true
        refreshButton.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.target = self
        refreshButton.action = #selector(refresh(_:))
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.maximumNumberOfLines = 4
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.cell?.truncatesLastVisibleLine = true
        actionButton.bezelStyle = .push
        actionButton.target = self
        actionButton.action = #selector(act(_:))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("review"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.onKey = { [weak self] in self?.handle($0) ?? false }
        table.onMenu = { [weak self] in self?.menu(for: $0) }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let message = NSStackView(views: [messageLabel, actionButton])
        message.orientation = .vertical
        message.spacing = 10
        let top = NSStackView(views: [titleLabel, NSView(), refreshButton])
        let root = NSView()
        let content = NSStackView(views: [top, noteLabel])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 4
        content.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 10)
        for view in [content, scroll, message] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            top.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -22),
            noteLabel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -22),
            scroll.topAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),
        ])
        view = root
        describe()
        update()
    }

    private func describe() {
        guard isViewLoaded else { return }
        titleLabel.stringValue = monitor.service.requests
        refreshButton.toolTip = "Ask \(monitor.service.name) now"
        table.setAccessibilityLabel(monitor.service.requests)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // The ages grow also while nothing else changes.
        clock = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.redrawCells() }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        clock?.invalidate()
        clock = nil
    }

    private func redrawCells() { table.enumerateAvailableRowViews { view, _ in view.subviews.forEach { $0.needsDisplay = true } } }

    func update() {
        guard isViewLoaded else { return }
        let inbox = monitor.inbox, problem = monitor.problem
        var new: [Row] = []
        for group in ReviewInbox.Group.allCases {
            guard let pulls = inbox?[group], !pulls.isEmpty else { continue }
            let isOpen = !closed.contains(group)
            new.append(.group(group, count: pulls.count, isOpen: isOpen))
            if isOpen { new += (pulls.filter(isOwn) + pulls.filter { !isOwn($0) }).map { .pull($0, group, place: isOwn($0) ? nil : $0.id.repository) } }
        }
        let note = new.isEmpty ? nil : problem.map { "Not up to date. " + $0.text } ?? inbox?.warning
        noteLabel.stringValue = note ?? ""
        noteLabel.isHidden = note == nil
        messageLabel.isHidden = !new.isEmpty
        messageLabel.stringValue = problem?.text ?? (inbox == nil ? "Loading\u{2026}" : [monitor.service == .gitLab ? "No merge requests wait for you." : "No pull requests wait for you.", inbox?.warning ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n"))
        actionButton.title = problem?.needsLogin == true ? "Log In\(monitor.service == .bitbucket ? "\u{2026}" : "")" : "Try Again"
        actionButton.isHidden = !new.isEmpty || problem == nil
        guard new != rows else { return }
        let origin = scroll.contentView.bounds.origin
        rows = new
        isApplying = true
        table.reloadData()
        isApplying = false
        select()
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(NSRect(origin: origin, size: scroll.contentView.bounds.size)).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func focus() { view.window?.makeFirstResponder(table) }

    private func isOwn(_ pull: PullRequest) -> Bool { ownRepositories.contains { $0.caseInsensitiveCompare(pull.id.repository) == .orderedSame } }

    private func select() {
        guard isViewLoaded else { return }
        isApplying = true
        defer { isApplying = false }
        // One can be in two groups; the row that was clicked stays.
        if let shown, rows.indices.contains(table.selectedRow), rows[table.selectedRow].pull?.id == shown { return }
        let row = shown.flatMap { id in rows.firstIndex { $0.pull?.id == id } }
        table.selectRowIndexes(row.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    }

    @objc private func refresh(_ sender: Any?) { monitor.refresh() }
    @objc private func act(_ sender: Any?) { if monitor.problem?.needsLogin == true { onLogIn() } else { monitor.refresh() } }
    @objc private func clicked(_ sender: Any?) { activate(table.clickedRow) }

    func activate(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        switch rows[index] {
        case .group(let group, _, _):
            if closed.remove(group) == nil { closed.insert(group) }
            update()
        case .pull(let pull, _, _): onOpen(pull)
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, [36, 76, 49].contains(event.keyCode), table.selectedRow >= 0 else { return false }
        activate(table.selectedRow)
        return true
    }

    private func menu(for index: Int) -> NSMenu? {
        guard rows.indices.contains(index), let pull = rows[index].pull else { return nil }
        guard let page = monitor.source.page(of: pull.id) else { return nil }
        return MenuAction.menu([
            MenuAction("Open on \(monitor.service.name)") { NSWorkspace.shared.open(page) },
            MenuAction("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(page.absoluteString, forType: .string)
            },
        ])
    }
}

extension ReviewsViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].pull == nil ? 32 : 48 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].pull != nil }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ReviewRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = ReviewCell()
        cell.service = monitor.service
        cell.row = rows[row]
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying, NSApp.currentEvent?.type != .leftMouseDown, NSApp.currentEvent?.type != .leftMouseUp,
              rows.indices.contains(table.selectedRow), let pull = rows[table.selectedRow].pull else { return }
        onOpen(pull)
    }
}

/// A soft fill in place of the accent color, on which the states would not be readable.
private final class ReviewRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.inactiveSelection.withAlphaComponent(isEmphasized ? 1 : 0.6).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class ReviewCell: NSTableCellView {
    var service = ReviewService.gitHub
    var row: ReviewsViewController.Row = .group(.waiting, count: 0, isOpen: true) { didSet { describe() } }

    override var isFlipped: Bool { true }

    private func describe() {
        needsDisplay = true
        switch row {
        case .group(let group, let count, _):
            setAccessibilityLabel("\(group.title(service)), \(count)")
        case .pull(let pull, let group, _):
            let status = pull.status(in: group).text
            toolTip = "\(pull.title)\n\(pull.id.repository) \(pull.id.label), by \(pull.author)\n\(status)"
            setAccessibilityLabel("\(pull.title), number \(pull.id.number), by \(pull.author), \(status)")
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    override func draw(_ dirtyRect: NSRect) {
        switch row {
        case .group(let group, let count, let isOpen): draw(group, count, isOpen)
        case .pull(let pull, let group, let place): draw(pull, group, place)
        }
    }

    @discardableResult
    private func draw(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, middle: CGFloat, width: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let size = line.size(), shown = min(ceil(size.width), max(0, width))
        line.draw(with: NSRect(x: x, y: middle - size.height / 2, width: shown, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return x + shown
    }

    private func draw(_ image: NSImage?, center: NSPoint) {
        guard let image else { return }
        image.draw(in: NSRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func draw(_ group: ReviewInbox.Group, _ count: Int, _ isOpen: Bool) {
        let area = NSRect(x: 6, y: 5, width: bounds.width - 12, height: 23)
        ChatTheme.cardBackground.setFill()
        NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5).fill()
        var x = draw(group.title(service), .systemFont(ofSize: 11, weight: .medium), .secondaryLabelColor, x: 14, middle: area.midY)
        x = draw(String(count), .monospacedDigitSystemFont(ofSize: 11, weight: .regular), .tertiaryLabelColor, x: x + 5, middle: area.midY)
        draw(ReviewLook.symbol(isOpen ? "chevron.down" : "chevron.right", .tertiaryLabelColor, size: 8, weight: .semibold), center: NSPoint(x: x + 11, y: area.midY))
    }

    private func draw(_ pull: PullRequest, _ group: ReviewInbox.Group, _ place: String?) {
        let first: CGFloat = 15, second: CGFloat = 34, right = bounds.maxX - 14
        let status = pull.status(in: group)
        draw(ReviewLook.icon(pull.state, size: 14), center: NSPoint(x: right - 6, y: first))
        Avatar.draw(pull.author, in: NSRect(x: right - 34, y: first - 8, width: 16, height: 16))
        let x = draw(pull.id.label, .monospacedDigitSystemFont(ofSize: 12, weight: .regular), .secondaryLabelColor, x: 14, middle: first)
        draw(pull.title, .systemFont(ofSize: 12, weight: .medium), .labelColor, x: x + 6, middle: first, width: right - 42 - x - 6)
        let age = NSAttributedString(string: ReviewLook.age(pull.updated), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor])
        age.draw(at: NSPoint(x: right - age.size().width, y: second - age.size().height / 2))
        draw(ReviewLook.symbol(status.symbol, status.color, size: 11), center: NSPoint(x: 20, y: second))
        draw(status.text + (place.map { "  \u{00B7}  \($0)" } ?? ""), .systemFont(ofSize: 11), .secondaryLabelColor, x: 32, middle: second,
             width: right - age.size().width - 8 - 32)
    }
}

extension ReviewInbox.Group {
    func title(_ service: ReviewService) -> String {
        switch self {
        case .waiting: "Waiting for your review"
        case .reviewing: "You\u{2019}re reviewing"
        case .own: "Your \(service.request)s"
        case .completed: "Completed"
        }
    }
}
