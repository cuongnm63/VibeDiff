import AppKit
import VibeDiffCore

/// Finds a file or a folder by its name: one field in the middle of the window, with the results below it while there are any.
final class FileFinder: FloatingPanel {
    static let limit = 100
    private static let width: CGFloat = 620
    private static let rowHeight: CGFloat = 28
    private static let visibleRows = 12

    let table = NSTableView()
    private let message = NSTextField(labelWithString: "")
    private let read: () async throws -> FileTree
    private var tree: FileTree?
    private var failure: String?
    private var reading: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var query: FileQuery?
    /// Return was pressed before the results were there.
    private var opensFirst = false
    /// Those of folders end with a slash.
    private(set) var paths: [String] = []
    private var listHeight: NSLayoutConstraint!
    /// What git says about a file, for its color.
    var mark: (String) -> FileMark? = { _ in nil }
    var onOpen: (_ path: String, _ line: Int?) -> Void = { _, _ in }
    var onOpenFolder: (String) -> Void = { _ in }
    /// False from a change of the text until its results are shown.
    var isSettled: Bool { task == nil && (tree != nil || failure != nil) }
    var status: String? { message.isHidden ? nil : message.stringValue }

    init(read: @escaping () async throws -> FileTree) {
        self.read = read
        super.init(placeholder: "Go to file or folder")
        field.font = .systemFont(ofSize: 18)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.onChange = { [weak self] _ in 
            self?.opensFirst = false
            self?.search()
        }
        field.onCommand = { [weak self] in self?.handle($0) ?? false }
        let scroll = Self.style(table, label: "Files and folders")
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        message.isHidden = true
        for view in [field, message] as [NSView] {
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        for view in [field, scroll, message] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4),
            listHeight,
            message.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func placement(in host: NSView) -> [NSLayoutConstraint] {
        // Weaker than what holds the panes and the window at their size.
        let width = widthAnchor.constraint(equalToConstant: Self.width)
        width.priority = NSLayoutConstraint.Priority(200)
        listHeight.priority = NSLayoutConstraint.Priority(200)
        // Above the middle, so that the list below the field has room.
        let top = NSLayoutConstraint(item: self, attribute: .top, relatedBy: .equal, toItem: host, attribute: .bottom, multiplier: 0.22, constant: 0)
        return [
            width, top,
            centerXAnchor.constraint(equalTo: host.centerXAnchor),
            leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 16),
            bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor, constant: -16),
        ]
    }

    override func didOpen() {
        // Read every time: files come and go.
        reading = Task { [weak self, read] in
            let result: Result<FileTree, Error>
            do { result = .success(try await read()) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .success(let tree): self.tree = tree
            case .failure(let error): failure = (error as? GitError)?.message ?? error.localizedDescription
            }
            search()
        }
        search()
    }

    override func didClose() {
        reading?.cancel()
        task?.cancel()
        (reading, task, tree, failure, opensFirst) = (nil, nil, nil, nil, false)
        show([], message: nil)
    }

    // MARK: Searching

    private func search() {
        task?.cancel()
        task = nil
        guard isOpen else { return }
        if let failure { return show([], message: failure) }
        guard let query = FileQuery(field.stringValue) else { return show([], message: nil) }
        // The search starts again when the files are read.
        guard let tree else { return show([], message: "Reading files\u{2026}") }
        task = Task { [weak self] in
            let found = await tree.files(matching: query, folders: true, limit: Self.limit)
            guard !Task.isCancelled, let self else { return }
            task = nil
            self.query = query
            show(found, message: found.isEmpty ? "No matches" : nil)
            if opensFirst { open(0) }
        }
    }

    private func show(_ paths: [String], message text: String?) {
        self.paths = paths
        message.stringValue = text ?? ""
        message.isHidden = text == nil
        table.reloadData()
        listHeight.constant = CGFloat(min(max(paths.count, text == nil ? 0 : 1), Self.visibleRows)) * Self.rowHeight
        if !paths.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
    }

    // MARK: Keys and clicks

    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.insertNewline(_:)):
            // While a search runs the list belongs to an older text.
            if isSettled { open(table.selectedRow) } else { opensFirst = true }
        case #selector(NSResponder.cancelOperation(_:)): close(restoringFocus: true)
        default: return false
        }
        return true
    }

    private func select(_ row: Int) {
        guard paths.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked(_ sender: Any?) { open(table.clickedRow) }

    private func open(_ row: Int) {
        guard paths.indices.contains(row) else { return }
        let path = paths[row]
        // `query` may be older than a line number that was typed since.
        let line = FileQuery(field.stringValue)?.line
        close(restoringFocus: false)
        if path.hasSuffix("/") { onOpenFolder(TreeRow.folderPath(path)) } else { onOpen(path, line) }
    }
}

extension FileFinder: NSTableViewDataSource, NSTableViewDelegate {
    private static let cell = NSUserInterfaceItemIdentifier("FileFinderCell")

    func numberOfRows(in tableView: NSTableView) -> Int { paths.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FilterListRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cell, owner: nil) as? FilterListCell ?? FilterListCell(identifier: Self.cell, twoLines: false)
        let isFolder = paths[row].hasSuffix("/"), path = (isFolder ? TreeRow.folderPath(paths[row]) : paths[row]) as NSString, name = path.lastPathComponent, folder = path.deletingLastPathComponent
        let marks = query?.marks(name: name, folder: folder) ?? FilterMatch(index: 0, titleRanges: [], detailRanges: [])
        cell.show(.init(id: path as String, title: name, detail: folder, color: isFolder ? nil : mark(path as String)?.color, icon: isFolder ? .folder(path as String, isOpen: false) : .file(path as String)), marks, hasMenu: false, remove: nil)
        return cell
    }
}
