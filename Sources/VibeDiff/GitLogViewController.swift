import AppKit
import VibeDiffCore

/// A tab below the code: the commits of the repository, of one file or of some lines, with what the chosen one changed.
final class GitLogViewController: NSViewController {
    static let page = 200
    /// nil for the whole repository; only that one has branches at the left and the lines between commits.
    let scope: HistoryScope?
    private let model: ProjectModel

    let branchList = TreeListView(label: "Branches")
    let table = CommitTable()
    let field = QueryField(placeholder: "Message or commit")
    let fileList = TreeListView(label: "Files of the commit")
    private let scroll = NSScrollView()
    private let split = NSSplitView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    private(set) var commits: [Commit] = []
    private var graph = CommitGraph()
    private var lanes: [CommitGraph.Row] = []
    private var branches: [Branch] = []
    /// Those that were opened or closed by hand.
    private var openFolders: [String: Bool] = [:]
    private var authors: [String] = []
    /// The state of the branches that `authors` was read for.
    private var authorsState: Data?
    private var authorsTask: Task<Void, Never>?
    /// The row whose commits are shown.
    private var chosen = GitLogViewController.allID
    /// The full reference; nil for all of them.
    var chosenBranch: String? { chosen.range(of: "refs/").map { String(chosen[$0.lowerBound...]) } }
    /// Alone, or on the chosen branch.
    var chosenAuthor: String? { chosen.hasPrefix(Self.authorPrefix) ? chosen.dropFirst(Self.authorPrefix.count).split(separator: "\n", maxSplits: 1).first.map(String.init) : nil }
    private var text = ""
    private var files: [ChangedFile] = []
    private var hasMore = false
    private var task: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var wanted: String?
    private var state: (references: Data, head: GitHead?)?
    private var hasPlacedPanes = false

    /// A click or Return on a file.
    var onOpen: (ChangedFile) -> Void = { _ in }
    /// The arrow keys went to a file.
    var onMove: (ChangedFile) -> Void = { _ in }
    /// A double click on a commit.
    var onOpenCommit: (Commit) -> Void = { _ in }
    var onCommitMenu: (Commit) -> NSMenu? = { _ in nil }
    var onBranchMenu: (Branch, _ isCurrent: Bool) -> NSMenu? = { _, _ in nil }
    var status: String { statusLabel.isHidden ? "" : statusLabel.stringValue }
    var message: String { messageLabel.stringValue }

    init(model: ProjectModel, title: String, scope: HistoryScope? = nil) {
        self.model = model
        self.scope = scope
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("commit"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Commits")
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.onMenu = { [weak self] row in
            guard let self, commits.indices.contains(row) else { return nil }
            return onCommitMenu(commits[row])
        }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        field.controlSize = .small
        field.font = .systemFont(ofSize: 11)
        field.onChange = { [weak self] in self?.search($0) }
        field.onCommand = { [weak self] command in
            guard let self else { return false }
            switch command {
            case #selector(NSResponder.cancelOperation(_:)):
                guard !field.stringValue.isEmpty else { return false }
                field.stringValue = ""
                search("")
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)): focusList()
            default: return false
            }
            return true
        }
        branchList.onOpen = { [weak self] in self?.choose($0.id) }
        branchList.onMove = branchList.onOpen
        branchList.onToggle = { [weak self] id in
            guard let self else { return }
            openFolders[id] = branchList.rows.first { $0.id == id }?.kind == .folder(isOpen: false)
            showBranches()
            if id.hasPrefix(Self.authorPrefix), id.hasSuffix("\n") { choose(id) }
        }
        branchList.onMenu = { [weak self] row in
            guard let self, let branch = branch(row) else { return nil }
            return onBranchMenu(branch, isCurrent(branch))
        }
        fileList.onOpen = { [weak self] row in if let self, let file = files.first(where: { $0.path == row.id }) { onOpen(file) } }
        fileList.onMove = { [weak self] row in if let self, let file = files.first(where: { $0.path == row.id }) { onMove(file) } }

        messageLabel.font = .systemFont(ofSize: 12, weight: .medium)
        messageLabel.isSelectable = true
        messageLabel.maximumNumberOfLines = 8
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.cell?.truncatesLastVisibleLine = true
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.isSelectable = true
        detailLabel.maximumNumberOfLines = 2
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center

        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        if scope == nil { split.addArrangedSubview(branchList) }
        split.addArrangedSubview(logPane())
        split.addArrangedSubview(detailPane())
        // The commits get what a wider window gives.
        for (index, pane) in split.arrangedSubviews.enumerated() {
            split.setHoldingPriority(NSLayoutConstraint.Priority(index == split.arrangedSubviews.count - 2 ? 240 : 260), forSubviewAt: index)
            pane.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        view = split
        showDetails(nil)
        reload()
    }

    private func logPane() -> NSView {
        let pane = NSView()
        for child in [field, scroll, statusLabel] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(child)
        }
        // `git log -L` and `--follow` look at every commit anyway, but not for a text as well.
        field.isHidden = scope != nil
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: pane.topAnchor, constant: 4),
            field.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 8),
            field.widthAnchor.constraint(equalToConstant: 220),
            scroll.topAnchor.constraint(equalTo: scope == nil ? field.bottomAnchor : pane.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -24),
        ])
        return pane
    }

    private func detailPane() -> NSView {
        let pane = NSView()
        for child in [messageLabel, detailLabel, fileList] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            pane.addSubview(child)
        }
        NSLayoutConstraint.activate([
            messageLabel.topAnchor.constraint(equalTo: pane.topAnchor, constant: 8),
            messageLabel.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 10),
            messageLabel.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -10),
            detailLabel.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 4),
            detailLabel.leadingAnchor.constraint(equalTo: messageLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: messageLabel.trailingAnchor),
            fileList.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 6),
            fileList.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            fileList.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            fileList.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
        ])
        return pane
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !hasPlacedPanes, split.bounds.width > 300 else { return }
        hasPlacedPanes = true
        let width = split.bounds.width
        if scope == nil { split.setPosition(min(190, width * 0.22), ofDividerAt: 0) }
        split.setPosition(width - min(300, width * 0.3), ofDividerAt: split.arrangedSubviews.count - 2)
    }

    @objc private func doubleClicked(_ sender: Any?) { if commits.indices.contains(table.clickedRow) { onOpenCommit(commits[table.clickedRow]) } }

    func focus() { focusList() }

    private func focusList() {
        view.window?.makeFirstResponder(table)
        if table.selectedRow < 0, !commits.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    func stop() {
        for task in [task, detailTask, refreshTask, authorsTask] { task?.cancel() }
    }

    // MARK: Commits

    private var wantedScope: HistoryScope { scope ?? chosenBranch.map { .branch($0) } ?? .all }

    private func search(_ text: String) {
        guard text != self.text else { return }
        self.text = text
        wanted = nil
        reload(after: .milliseconds(200))
    }

    private func choose(_ id: String) {
        guard id != chosen else { return }
        chosen = id
        reload()
    }

    /// Selects a commit, wherever it is.
    func show(commit id: String) {
        loadViewIfNeeded()
        if select(id) { return }
        chosen = Self.allID
        field.stringValue = id
        text = id
        wanted = id
        showBranches()
        reload()
    }

    @discardableResult
    private func select(_ id: String) -> Bool {
        guard let row = commits.firstIndex(where: { $0.id == id }) else { return false }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }

    /// Called after every look at the disk; reads again only when a branch, a tag or HEAD moved.
    func refresh() {
        guard isViewLoaded, !view.isHiddenOrHasHiddenAncestor, refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            guard let references = try? await self?.model.read({ try await $0.referencesState() }), let self, !Task.isCancelled else {
                self?.refreshTask = nil
                return
            }
            refreshTask = nil
            let isSame = state.map { $0.references == references && $0.head == self.model.head } ?? false
            if !isSame { reload() }
        }
    }

    private func reload(after delay: Duration = .zero) {
        task?.cancel()
        let scope = wantedScope, text = text, author = chosenAuthor, limit = min(1000, max(Self.page, commits.count)), selected = wanted ?? selectedCommit?.id
        if commits.isEmpty { showStatus("Loading\u{2026}") }
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let model = self?.model else { return }
            do {
                let head = model.head
                let (references, branches, found) = try await model.read { git in
                    async let references = git.referencesState()
                    async let branches = self?.scope == nil ? git.branches() : []
                    async let found = git.history(scope, containing: text, by: author, limit: limit)
                    return try await (references, branches, found)
                }
                guard !Task.isCancelled, let self else { return }
                state = (references, head)
                self.branches = branches
                showBranches()
                readAuthors(for: references)
                commits = []
                graph = CommitGraph()
                lanes = []
                add(found, asked: limit)
                wanted = nil
                applySelection(selected)
                showStatus(commits.isEmpty ? text.isEmpty && author == nil ? "No commits yet" : "No commit matches" : "")
            } catch {
                guard !Task.isCancelled, let self else { return }
                showStatus((error as? GitError)?.message ?? error.localizedDescription)
            }
        }
    }

    private func readAuthors(for references: Data) {
        guard scope == nil, references != authorsState else { return }
        authorsState = references
        authorsTask?.cancel()
        authorsTask = Task { [weak self] in
            guard let found = try? await self?.model.read({ try await $0.authors() }), !Task.isCancelled, let self, found != authors else { return }
            authors = found
            showBranches()
        }
    }

    private func add(_ found: [Commit], asked: Int) {
        commits += found
        // A commit found by its number comes on top of those asked for.
        hasMore = found.count >= asked
        // With commits left out, the lines between the others would be wrong.
        if scope == nil, text.isEmpty, chosenAuthor == nil { lanes += found.map { graph.add($0.id, parents: $0.parents) } }
        table.reloadData()
    }

    private func applySelection(_ id: String?) {
        if let id, select(id) { return }
        table.deselectAll(nil)
        if table.selectedRow < 0 { showDetails(nil) }
        // The history of a file begins with its latest change, as it is what one asks for.
        if scope != nil, !commits.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    @objc private func scrolled(_ note: Notification) {
        let visible = table.rows(in: scroll.contentView.bounds)
        guard hasMore, visible.location + visible.length > commits.count - 30 else { return }
        hasMore = false
        let scope = wantedScope, text = text, author = chosenAuthor, count = commits.count
        task = Task { [weak self] in
            guard let found = try? await self?.model.read({ try await $0.history(scope, containing: text, by: author, skip: count, limit: Self.page) }),
                  !Task.isCancelled, let self else { return }
            let known = Set(commits.suffix(Self.page).map(\.id)), selected = selectedCommit?.id
            let new = found.filter { !known.contains($0.id) }
            add(new, asked: Self.page)
            hasMore = found.count >= Self.page
            if let selected, let row = commits.firstIndex(where: { $0.id == selected }) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
    }

    private func showStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.isHidden = text.isEmpty
    }

    // MARK: Branches

    private static let allID = "all", authorPrefix = "author:"
    /// The line break keeps the name apart from what follows.
    private static func authorID(_ name: String) -> String { authorPrefix + name + "\n" }
    private func branch(_ row: TreeRow) -> Branch? { row.isFolder ? nil : branches.first { row.id.hasSuffix($0.reference) && row.id.dropLast($0.reference.count).last.map { "/\n".contains($0) } == true } }

    private func isCurrent(_ branch: Branch) -> Bool { !branch.isRemote && model.head == .branch(branch.name) }

    /// `id` goes in front of the ids of the rows. A folder is closed, unless the current branch is in it or it is a remote.
    private func add(_ folder: BranchFolder, id: String, depth: Int, opensAll: Bool = false, to rows: inout [TreeRow]) {
        for inner in folder.folders {
            let own = id + inner.path, isOpen = openFolders[own] ?? (opensAll || inner.contains(where: isCurrent))
            rows.append(TreeRow(id: own, name: inner.name, depth: depth, kind: .folder(isOpen: isOpen), symbol: "folder", trailing: "\(inner.count)", toolTip: inner.path))
            if isOpen { add(inner, id: id, depth: depth + 1, to: &rows) }
        }
        for entry in folder.entries {
            rows.append(TreeRow(id: id + entry.branch.reference, name: entry.name, depth: depth, symbol: isCurrent(entry.branch) ? "checkmark" : "arrow.triangle.branch", toolTip: entry.branch.name))
        }
    }

    private func showBranches() {
        guard scope == nil else { return }
        var rows = [TreeRow(id: Self.allID, name: "All Branches")]
        func addSection(_ title: String, count: Int, _ content: () -> Void) {
            guard count > 0 else { return }
            let isOpen = openFolders[title] ?? true
            rows.append(TreeRow(id: title, name: title, kind: .folder(isOpen: isOpen), trailing: "\(count)"))
            if isOpen { content() }
        }
        for (title, isRemote) in [("Local", false), ("Remote", true)] {
            let tree = BranchFolder(of: branches.filter { $0.isRemote == isRemote })
            addSection(title, count: tree.count) { add(tree, id: title + "/", depth: 1, opensAll: isRemote, to: &rows) }
        }
        // Each with the branches that they were the last to work on.
        let byAuthor = Dictionary(grouping: branches, by: \.author)
        let names = Set(authors).union(byAuthor.keys).filter { !$0.isEmpty }.sorted(by: BranchFolder.isBefore)
        addSection("Authors", count: names.count) {
            for name in names {
                let id = Self.authorID(name), own = BranchFolder(of: byAuthor[name] ?? []), isOpen = openFolders[id] ?? false
                rows.append(TreeRow(id: id, name: name, depth: 1, kind: own.count > 0 ? .folder(isOpen: isOpen) : .leaf, symbol: "person", trailing: own.count > 0 ? "\(own.count)" : "",
                                    toolTip: "Commits by \(name)"))
                if isOpen { add(own, id: id, depth: 2, opensAll: true, to: &rows) }
            }
        }
        branchList.show(rows)
        if branchList.selectedRow == nil { branchList.select(chosen, revealing: false) }
    }

    // MARK: Details

    var selectedCommit: Commit? { commits.indices.contains(table.selectedRow) ? commits[table.selectedRow] : nil }
    private var detailed: String?

    private func showDetails(_ commit: Commit?) {
        detailed = commit?.id
        detailTask?.cancel()
        messageLabel.stringValue = commit?.subject ?? ""
        detailLabel.stringValue = commit.map { "\($0.shortID)  \u{00B7}  \($0.author)  \u{00B7}  \(CommitCell.dates.string(from: $0.date))" } ?? "Choose a commit to see its files"
        detailLabel.toolTip = nil
        files = []
        fileList.show([])
        guard let commit else { return }
        detailTask = Task { [weak self] in
            guard let (message, files) = try? await self?.model.read({ git in
                async let message = git.message(of: commit.id)
                async let files = git.files(of: commit.revision)
                return try await (message, files)
            }), !Task.isCancelled, let self else { return }
            messageLabel.stringValue = message.text
            detailLabel.toolTip = "\(commit.id)\n\(commit.author) <\(message.email)>"
            self.files = files
            fileList.show(files.map { file in
                TreeRow(id: file.path, name: file.path, icon: .file(file.path), mark: FileMark(file), toolTip: file.oldPath.map { "\($0) \u{2192} \(file.path)" } ?? file.path)
            })
            if let path = commit.file?.path { fileList.select(path, revealing: true) }
        }
    }
}

extension GitLogViewController: NSTableViewDataSource, NSTableViewDelegate, NSSplitViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { commits.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: CommitCell.id, owner: nil) as? CommitCell ?? CommitCell()
        cell.show(commits[row], lanes: lanes.indices.contains(row) ? lanes[row] : nil)
        return cell
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { commits[row].subject }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let commit = selectedCommit, commit.id != detailed else { return }
        showDetails(commit)
        if let file = commit.file { onOpen(file) }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { proposed + 100 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { proposed - 100 }
}

final class CommitTable: NSTableView {
    var onMenu: (Int) -> NSMenu? = { _ in nil }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, row != selectedRow { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        return onMenu(row)
    }
}

/// One commit: the lines to its neighbours, the branches and tags that are at it, its subject, author and date.
final class CommitCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("CommitCell")
    private static let laneWidth: CGFloat = 12
    private static let mostLanes = 10
    private static let colors: [NSColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemTeal, .systemPink, .systemYellow]
    static let dates: DateFormatter = {
        let dates = DateFormatter()
        dates.dateStyle = .medium
        dates.timeStyle = .short
        dates.doesRelativeDateFormatting = true
        return dates
    }()

    /// For a narrow list.
    private static let days: DateFormatter = {
        let days = DateFormatter()
        days.dateStyle = .short
        days.doesRelativeDateFormatting = true
        return days
    }()

    private var commit: Commit?
    private var lanes: CommitGraph.Row?

    init() {
        super.init(frame: .zero)
        identifier = Self.id
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func show(_ commit: Commit, lanes: CommitGraph.Row?) {
        self.commit = commit
        self.lanes = lanes
        toolTip = commit.subject
        setAccessibilityLabel("\(commit.subject), \(commit.author), \(Self.dates.string(from: commit.date))")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let commit else { return }
        let isSelected = backgroundStyle == .emphasized
        let text: NSColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
        let faint: NSColor = isSelected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        var x: CGFloat = 8
        if let lanes {
            drawLanes(lanes, isSelected: isSelected)
            x += CGFloat(min(lanes.width, Self.mostLanes)) * Self.laneWidth + 4
        }
        let showsAuthor = bounds.width > 460, dateWidth: CGFloat = showsAuthor ? 150 : bounds.width > 240 ? 70 : 0, authorWidth: CGFloat = showsAuthor ? 120 : 0
        let end = bounds.width - dateWidth - authorWidth - 8
        for reference in commit.references where reference.kind != .head && x < end - 60 { x = drawChip(reference, at: x, end: end, isSelected: isSelected) + 5 }
        draw(commit.subject, in: NSRect(x: x, y: 0, width: max(0, end - x - 8), height: bounds.height), .systemFont(ofSize: 12), text)
        if showsAuthor { draw(commit.author, in: NSRect(x: end, y: 0, width: authorWidth - 8, height: bounds.height), .systemFont(ofSize: 11), faint) }
        if dateWidth > 0 {
            draw((showsAuthor ? Self.dates : Self.days).string(from: commit.date), in: NSRect(x: end + authorWidth, y: 0, width: dateWidth, height: bounds.height), .systemFont(ofSize: 11), faint)
        }
    }

    private func draw(_ string: String, in rect: NSRect, _ font: NSFont, _ color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let line = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let height = ceil(line.size().height)
        line.draw(with: NSRect(x: rect.minX, y: ((rect.height - height) / 2).rounded(), width: rect.width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawChip(_ reference: CommitReference, at x: CGFloat, end: CGFloat, isSelected: Bool) -> CGFloat {
        let color: NSColor = switch reference.kind {
        case .head, .branch: .systemGreen
        case .remote: .systemPurple
        case .tag: .systemOrange
        }
        let font = NSFont.systemFont(ofSize: 10, weight: .medium)
        let width = min(ceil((reference.name as NSString).size(withAttributes: [.font: font]).width) + 10, 180, end - x)
        let rect = NSRect(x: x, y: 4, width: width, height: bounds.height - 8)
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        color.withAlphaComponent(isSelected ? 0.45 : 0.18).setFill()
        shape.fill()
        color.withAlphaComponent(0.6).setStroke()
        shape.stroke()
        draw(reference.name, in: NSRect(x: x + 5, y: 0, width: width - 9, height: bounds.height), font, isSelected ? .alternateSelectedControlTextColor : .labelColor)
        return x + width
    }

    private func drawLanes(_ row: CommitGraph.Row, isSelected: Bool) {
        func x(_ lane: Int) -> CGFloat { 14 + CGFloat(min(lane, Self.mostLanes - 1)) * Self.laneWidth }
        let middle = bounds.midY, node = NSPoint(x: x(row.lane), y: middle)
        func stroke(_ lane: Int, _ draw: (NSBezierPath) -> Void) {
            let path = NSBezierPath()
            path.lineWidth = 1.5
            draw(path)
            Self.colors[lane % Self.colors.count].setStroke()
            path.stroke()
        }
        for lane in row.passing {
            stroke(lane) {
                $0.move(to: NSPoint(x: x(lane), y: 0))
                $0.line(to: NSPoint(x: x(lane), y: bounds.maxY))
            }
        }
        for (some, edge) in [(row.above, bounds.minY), (row.below, bounds.maxY)] {
            for lane in some {
                let half = (middle + edge) / 2
                stroke(lane) {
                    $0.move(to: NSPoint(x: x(lane), y: edge))
                    $0.curve(to: node, controlPoint1: NSPoint(x: x(lane), y: half), controlPoint2: NSPoint(x: node.x, y: half))
                }
            }
        }
        (isSelected ? NSColor.alternateSelectedControlTextColor : Self.colors[row.lane % Self.colors.count]).setFill()
        NSBezierPath(ovalIn: NSRect(x: node.x - 4, y: node.y - 4, width: 8, height: 8)).fill()
    }
}
