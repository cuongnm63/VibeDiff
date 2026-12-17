import AppKit
import VibeDiffCore

/// Search in the whole project: a field with results below it, over the top of the code pane.
final class SearchPanel: NSView {
    enum State: Equatable { case idle, searching, found(count: Int, files: Int, hasMore: Bool), nothing, failed(String) }

    static let limit = 500
    static let delay: Duration = .milliseconds(200)
    private static let size = NSSize(width: 720, height: 420)

    enum Row: Equatable { case file(String), match(SearchMatch) }

    let field = QueryField(placeholder: "Search in project (a capital letter makes case count)")
    let table = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let search: (String, Int) async throws -> [SearchMatch]
    private(set) var rows: [Row] = []
    /// The text that `rows` belong to.
    private var query: SearchQuery?
    /// The text of the last search, running or done.
    private var searchedText: String?
    private var task: Task<Void, Never>?
    /// An answer that came while an input method was composing: the list must not change under it.
    private var held: (result: Result<[SearchMatch], Error>, query: SearchQuery)?
    private var focus: FocusMemory?
    private var focusWatch: NSKeyValueObservation?
    var onOpen: (SearchMatch) -> Void = { _ in }

    private(set) var state = State.idle { didSet { showState() } }
    var status: String { statusLabel.stringValue }
    var isOpen: Bool { superview != nil }
    var isSearching: Bool { task != nil }

    /// `search` gets the text and the most matches it may return.
    init(search: @escaping (String, Int) async throws -> [SearchMatch]) {
        self.search = search
        super.init(frame: .zero)
        layOut()
        field.onChange = { [weak self] in self?.textChanged($0) }
        field.onCommand = { [weak self] in self?.handle($0) ?? false }
        showState()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func layOut() {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow?.shadowBlurRadius = 18
        shadow?.shadowOffset = NSSize(width: 0, height: -6)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 20
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        // The field keeps the keyboard, so typing goes on after a click.
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.setAccessibilityLabel("Search results")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        for view in [statusLabel, field] {
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }

        let content = NSView()
        box.contentView = content
        for (view, parent) in [(field, content), (scroll, content), (statusLabel, content), (box, self)] as [(NSView, NSView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            statusLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    // The code under the panel would show its text cursor here.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}

    // MARK: Opening and closing

    /// Shows the panel over the top of `host` with the last text selected, and searches for it again: files may have changed.
    func open(over host: NSView) {
        if !isOpen {
            focus = FocusMemory(host.window)
            translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(self)
            let width = widthAnchor.constraint(equalToConstant: Self.size.width)
            let height = heightAnchor.constraint(equalToConstant: Self.size.height)
            // Weaker than what holds the panes and the window at their size.
            for wish in [width, height] { wish.priority = NSLayoutConstraint.Priority(200) }
            NSLayoutConstraint.activate([
                width, height,
                centerXAnchor.constraint(equalTo: host.centerXAnchor),
                topAnchor.constraint(equalTo: host.topAnchor, constant: 20),
                leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 16),
                bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor, constant: -16),
            ])
            host.layoutSubtreeIfNeeded()
            searchAgain(after: .zero)
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        // A click or a shortcut that takes the keyboard to another pane means the user is done here.
        focusWatch = window?.observe(\.firstResponder) { [weak self] _, _ in
            // The responder passes through the window itself while the field is being set up.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.closeIfFocusLeft() } }
        }
    }

    /// Ends the search and forgets the results; the text stays for the next time.
    func close(restoringFocus: Bool) {
        guard isOpen else { return }
        focusWatch = nil
        task?.cancel()
        task = nil
        let window = window
        let hadFocus = hasFocus
        if restoringFocus, let host = superview { focus?.restore(or: host) }
        removeFromSuperview()
        if !restoringFocus, hadFocus { window?.makeFirstResponder(nil) }
        focus = nil
        searchedText = nil
        held = nil
        show([], for: nil)
        state = .idle
    }

    private var hasFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }

    private func closeIfFocusLeft() {
        if isOpen, !hasFocus { close(restoringFocus: false) }
    }

    // MARK: Searching

    private func textChanged(_ text: String) {
        guard isOpen else { return }
        // Composing that was given up leaves the text as it was, and its search still stands.
        guard text == searchedText else { return searchAgain(after: Self.delay) }
        if let held {
            self.held = nil
            finish(held.result, for: held.query)
        }
    }

    private func searchAgain(after delay: Duration) {
        task?.cancel()
        held = nil
        let text = field.stringValue
        searchedText = text
        guard let query = SearchQuery(text) else {
            task = nil
            show([], for: nil)
            state = .idle
            return
        }
        state = .searching
        // Every new search cancels the one before, and a cancelled one shows nothing, so results never arrive out of order.
        task = Task { [weak self, search] in
            let result: Result<[SearchMatch], Error>
            do {
                try await Task.sleep(for: delay)
                // One more than is shown tells whether there are more.
                result = .success(try await search(text, Self.limit + 1))
            } catch {
                result = .failure(error)
            }
            if !Task.isCancelled { self?.finish(result, for: query) }
        }
    }

    private func finish(_ result: Result<[SearchMatch], Error>, for query: SearchQuery) {
        task = nil
        if field.isComposing {
            held = (result, query)
            return
        }
        switch result {
        case .success(let matches):
            let shown = Array(matches.prefix(Self.limit))
            show(shown, for: query)
            state = shown.isEmpty ? .nothing : .found(count: shown.count, files: rows.count - shown.count, hasMore: matches.count > Self.limit)
        case .failure(let error):
            show([], for: nil)
            state = .failed((error as? GitError)?.message ?? error.localizedDescription)
        }
    }

    private func show(_ matches: [SearchMatch], for query: SearchQuery?) {
        self.query = query
        rows = []
        var path: String?
        for match in matches {
            if match.path != path { rows.append(.file(match.path)) }
            path = match.path
            rows.append(.match(match))
        }
        table.reloadData()
        if rows.count > 1 {
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
    }

    private func showState() {
        statusLabel.textColor = if case .failed = state { .systemRed } else { .secondaryLabelColor }
        statusLabel.stringValue = switch state {
        case .idle: "Type to search in all files that git does not ignore"
        case .searching: "Searching\u{2026}"
        case .nothing: "No results"
        case .failed(let message): message
        case .found(_, _, hasMore: true): "Showing the first \(Self.limit) results"
        case .found(let count, let files, _): "\(count) \(count == 1 ? "result" : "results") in \(files) \(files == 1 ? "file" : "files")"
        }
        statusLabel.toolTip = statusLabel.stringValue
    }

    // MARK: Keys and clicks

    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            // While a search runs the list belongs to an older text.
            if state != .searching { open(table.selectedRow) }
        case #selector(NSResponder.cancelOperation(_:)): close(restoringFocus: true)
        default: return false
        }
        return true
    }

    private func move(by step: Int) {
        var row = table.selectedRow + step
        while rows.indices.contains(row), case .file = rows[row] { row += step }
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        // The name of the file above the first match comes into view with it.
        table.scrollRowToVisible(row == 1 ? 0 : row)
    }

    @objc private func clicked(_ sender: Any?) { open(table.clickedRow) }

    private func open(_ row: Int) {
        guard rows.indices.contains(row), case .match(let match) = rows[row] else { return }
        onOpen(match)
    }
}

extension SearchPanel: NSTableViewDataSource, NSTableViewDelegate {
    private static let cell = NSUserInterfaceItemIdentifier("SearchResultCell")

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .match = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SearchRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cell, owner: nil) as? SearchResultCell ?? SearchResultCell(identifier: Self.cell)
        switch rows[row] {
        case .file(let path): cell.show(path: path)
        case .match(let match): cell.show(line: match.line, text: Self.excerpt(of: match.text, for: query, columns: Int(tableView.bounds.width - 88) / 8))
        }
        return cell
    }

    /// The text of a result with the matches marked; it begins later when the first match would be past `columns` characters.
    static func excerpt(of text: String, for query: SearchQuery?, columns: Int) -> NSAttributedString {
        var line = String(text.drop { $0.isWhitespace })
        if let first = query?.ranges(in: line).first {
            let before = line.distance(from: line.startIndex, to: first.lowerBound)
            let end = before + line.distance(from: first.lowerBound, to: first.upperBound)
            if end > columns { line = "\u{2026}" + line.dropFirst(max(0, before - columns / 2)) }
        }
        // By scalar, not by character: a space can carry a combining mark, and the lengths must stay the same.
        var shown = ""
        for scalar in line.unicodeScalars { shown.unicodeScalars.append(scalar.properties.isWhitespace ? " " : scalar) }
        let result = NSMutableAttributedString(string: shown, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor,
        ])
        // Looked up in the line before its tabs became spaces; both have the same length.
        for range in query?.ranges(in: line) ?? [] {
            result.addAttributes([.backgroundColor: Theme.match, .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)],
                                 range: NSRange(range, in: line))
        }
        return result
    }
}

private final class SearchRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.selection.setFill()
        bounds.fill()
    }
}

private final class SearchResultCell: NSTableCellView {
    private let numberField = NSTextField(labelWithString: "")
    private let lineField = NSTextField(labelWithString: "")
    private let pathField = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        numberField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        numberField.textColor = .secondaryLabelColor
        numberField.alignment = .right
        lineField.lineBreakMode = .byTruncatingTail
        pathField.font = .systemFont(ofSize: 11, weight: .semibold)
        pathField.textColor = .secondaryLabelColor
        pathField.lineBreakMode = .byTruncatingMiddle
        for field in [numberField, lineField, pathField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(field)
            field.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            pathField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            pathField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            numberField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            numberField.widthAnchor.constraint(equalToConstant: 48),
            lineField.leadingAnchor.constraint(equalTo: numberField.trailingAnchor, constant: 12),
            lineField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(path: String) {
        // A line break in a name must not push the rest out of sight.
        pathField.stringValue = String(path.map { $0.isNewline ? "\u{21B5}" : $0 })
        pathField.toolTip = path
        pathField.isHidden = false
        numberField.isHidden = true
        lineField.isHidden = true
    }

    func show(line: Int, text: NSAttributedString) {
        numberField.stringValue = String(line)
        lineField.attributedStringValue = text
        pathField.isHidden = true
        numberField.isHidden = false
        lineField.isHidden = false
    }
}
