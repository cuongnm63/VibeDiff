import AppKit
import VibeDiffCore

/// "Find in Files", after WebStorm's: what to look for and where, the lines that have it, and the file around the chosen one.
final class SearchPanel: FloatingPanel {
    enum State: Equatable { case idle, searching, found(count: Int, files: Int, hasMore: Bool), nothing, failed(String) }

    static let limit = 500
    /// Files whose name has the text, above the lines.
    static let fileLimit = 8
    static let delay: Duration = .milliseconds(200)
    private static let size = NSSize(width: 980, height: 680)

    enum Row: Equatable { case file(String), match(SearchMatch) }

    let table = NSTableView()
    let caseButton = SearchPanel.toggle("Cc", "Match Case (\u{2325}C)"), wordsButton = SearchPanel.toggle("W", "Words (\u{2325}W)"), regexButton = SearchPanel.toggle(".*", "Regex (\u{2325}X)")
    let maskBox = NSButton(checkboxWithTitle: "File mask:", target: nil, action: nil)
    let maskField = QueryField(placeholder: "*.ts, !*.test.ts")
    let scopeControl = NSSegmentedControl(labels: ["In Project", "Directory"], trackingMode: .selectOne, target: nil, action: nil)
    let folderField = QueryField(placeholder: "src/components")
    private let openButton = NSButton(title: "Open File", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private let split = NSSplitView()
    private let previewPane = NSView()
    private(set) var preview: DiffPreview?
    private let search: (String, SearchOptions, Int) async throws -> [SearchMatch]
    private(set) var rows: [Row] = []
    /// The text that `rows` belong to.
    private var query: SearchQuery?
    /// The text of the last search, running or done.
    private var searchedText: String?
    private var task: Task<Void, Never>?
    typealias Answer = (matches: [SearchMatch], files: [String])
    /// An answer that came while an input method was composing: the list must not change under it.
    private var held: (result: Result<Answer, Error>, query: SearchQuery)?
    var onOpen: (SearchMatch) -> Void = { _ in }
    var onOpenFile: (String) -> Void = { _ in }
    /// Files whose name fits a text.
    var findFiles: (String) async -> [String] = { _ in [] }
    var makePreview: () -> DiffPreview? = { nil }
    /// The top folder, to color the results as their files are.
    var root: () -> URL? = { nil }
    /// By file and line from 0. A file is there from the moment it is asked for.
    private var colors: [String: [Int: [TokenSpan]]] = [:]
    /// One file after another, and only those whose results came into view.
    private var coloring: Task<Void, Never>?
    /// That of the open file, for the first choice of Directory.
    var openFolder: () -> String = { "" }

    private(set) var state = State.idle { didSet { showState() } }
    var status: String { statusLabel.stringValue }
    var isSearching: Bool { task != nil }

    /// `search` gets the text and the most matches it may return.
    init(search: @escaping (String, SearchOptions, Int) async throws -> [SearchMatch]) {
        self.search = search
        super.init(placeholder: "Search in all files")
        layOut()
        field.onChange = { [weak self] in self?.textChanged($0) }
        for field in [field, maskField, folderField] { field.onCommand = { [weak self] in self?.handle($0) ?? false } }
        for field in [maskField, folderField] { field.onChange = { [weak self] _ in self?.optionsChanged() } }
        for button in [caseButton, wordsButton, regexButton] {
            button.target = self
            button.action = #selector(toggled(_:))
        }
        maskBox.target = self
        maskBox.action = #selector(maskToggled(_:))
        scopeControl.target = self
        scopeControl.action = #selector(scopeChosen(_:))
        scopeControl.selectedSegment = 0
        openButton.target = self
        openButton.action = #selector(openSelected(_:))
        showOptions()
        showState()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func toggle(_ title: String, _ toolTip: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .accessoryBar
        button.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        button.refusesFirstResponder = true
        button.toolTip = toolTip
        button.setAccessibilityLabel(String(toolTip.prefix { $0 != "(" }))
        return button
    }

    var options: SearchOptions {
        var options = SearchOptions()
        options.matchesCase = caseButton.state == .on
        options.wholeWords = wordsButton.state == .on
        options.isRegex = regexButton.state == .on
        if maskBox.state == .on { options.mask = maskField.stringValue }
        if scopeControl.selectedSegment == 1 { options.folder = folderField.stringValue }
        return options
    }

    private func layOut() {
        let scroll = Self.style(table, label: "Search results")
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.doubleAction = #selector(openSelected(_:))
        let title = NSTextField(labelWithString: "Find in Files")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 15)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        for small in [maskField, folderField] {
            small.font = .systemFont(ofSize: 13)
        }
        maskBox.font = .systemFont(ofSize: 13)
        for view in [statusLabel, field, folderField] {
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        maskField.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(2), for: .horizontal)
        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        glass.contentTintColor = .secondaryLabelColor
        let hint = NSTextField(labelWithString: "\u{21A9} opens, \u{2191}\u{2193} choose, Esc closes")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        func line() -> NSView {
            let line = NSBox()
            line.boxType = .separator
            return line
        }
        let top = NSStackView(views: [title, statusLabel, maskBox, maskField]), middle = NSStackView(views: [glass, field, caseButton, wordsButton, regexButton])
        let scope = NSStackView(views: [scopeControl, folderField]), bottom = NSStackView(views: [hint, NSView(), openButton])
        middle.spacing = 6
        for stack in [top, middle, scope, bottom] { stack.setHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal) }
        split.isVertical = false
        split.dividerStyle = .thin
        split.addArrangedSubview(scroll)
        split.addArrangedSubview(previewPane)
        // Weaker than the wish for the panel's height.
        for (index, priority) in [Float(100), 90].enumerated() { split.setHoldingPriority(NSLayoutConstraint.Priority(priority), forSubviewAt: index) }
        let rows: [(NSView, inset: CGFloat, gap: CGFloat)] = [(top, 14, 10), (line(), 0, 8), (middle, 14, 8), (line(), 0, 8), (scope, 14, 8), (split, 0, 8), (line(), 0, 0), (bottom, 14, 8)]
        var above = content.topAnchor
        for (view, inset, gap) in rows {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: above, constant: gap),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            ])
            above = view.bottomAnchor
        }
        let maskWidth = maskField.widthAnchor.constraint(equalToConstant: 150)
        maskWidth.priority = NSLayoutConstraint.Priority(200)
        NSLayoutConstraint.activate([bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8), maskWidth])
    }

    private func showOptions() {
        maskField.isEnabled = maskBox.state == .on
        folderField.isHidden = scopeControl.selectedSegment == 0
    }

    private func optionsChanged() {
        showOptions()
        if isOpen { searchAgain(after: Self.delay) }
    }

    @objc private func toggled(_ sender: Any?) { optionsChanged() }

    @objc private func maskToggled(_ sender: Any?) {
        optionsChanged()
        window?.makeFirstResponder(maskBox.state == .on ? maskField : field)
    }

    @objc private func scopeChosen(_ sender: Any?) {
        if scopeControl.selectedSegment == 1, folderField.stringValue.isEmpty { folderField.stringValue = openFolder() }
        optionsChanged()
        window?.makeFirstResponder(scopeControl.selectedSegment == 1 ? folderField : field)
    }

    /// The keys of WebStorm for the three buttons; without this they would type letters such as \u{00E7}.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isOpen, event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .option,
           let button = [8: caseButton, 13: wordsButton, 7: regexButton][Int(event.keyCode)] {
            button.performClick(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// From the code below, which has no use for it.
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { close(restoringFocus: true) } else { super.keyDown(with: event) } }

    // MARK: Opening and closing

    /// In the middle of the window.
    override func placement(in host: NSView) -> [NSLayoutConstraint] {
        let width = widthAnchor.constraint(equalToConstant: Self.size.width)
        let height = heightAnchor.constraint(equalToConstant: Self.size.height)
        // Weaker than what holds the panes and the window at their size.
        for wish in [width, height] { wish.priority = NSLayoutConstraint.Priority(200) }
        return [
            width, height,
            centerXAnchor.constraint(equalTo: host.centerXAnchor),
            centerYAnchor.constraint(equalTo: host.centerYAnchor),
            leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 16),
            topAnchor.constraint(greaterThanOrEqualTo: host.topAnchor, constant: 16),
        ]
    }

    /// Searches for the last text again: files may have changed.
    override func didOpen() {
        split.setPosition(split.bounds.height * 0.45, ofDividerAt: 0)
        searchAgain(after: .zero)
    }

    /// Ends the search and forgets the results; the text stays for the next time.
    override func didClose() {
        task?.cancel()
        task = nil
        searchedText = nil
        held = nil
        show(([], []), for: nil)
        state = .idle
        preview?.stop()
        preview?.code.view.removeFromSuperview()
        preview = nil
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
        let options = options
        guard let query = SearchQuery(text, options: options) else {
            task = nil
            show(([], []), for: nil)
            state = .idle
            return
        }
        state = .searching
        // Every new search cancels the one before, and a cancelled one shows nothing, so results never arrive out of order.
        task = Task { [weak self, search, findFiles] in
            let result: Result<Answer, Error>
            do {
                try await Task.sleep(for: delay)
                // One more than is shown tells whether there are more.
                let matches = try await search(text, options, Self.limit + 1)
                let files = await findFiles(query.text).filter { options.accepts($0) && !query.ranges(in: ($0 as NSString).lastPathComponent).isEmpty }
                result = .success((matches, Array(files.prefix(Self.fileLimit))))
            } catch {
                result = .failure(error)
            }
            if !Task.isCancelled { self?.finish(result, for: query) }
        }
    }

    private func finish(_ result: Result<Answer, Error>, for query: SearchQuery) {
        task = nil
        if field.isComposing {
            held = (result, query)
            return
        }
        switch result {
        case .success(let answer):
            let shown = Array(answer.matches.prefix(Self.limit))
            show((shown, answer.files), for: query)
            state = rows.isEmpty ? .nothing : .found(count: shown.count, files: Set(shown.map(\.path)).count, hasMore: answer.matches.count > Self.limit)
        case .failure(let error):
            show(([], []), for: nil)
            state = .failed((error as? GitError)?.message ?? error.localizedDescription)
        }
    }

    private func show(_ answer: Answer, for query: SearchQuery?) {
        self.query = query
        rows = answer.files.map { .file($0) } + answer.matches.map { .match($0) }
        coloring?.cancel()
        coloring = nil
        colors = [:]
        table.reloadData()
        if !rows.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        showPreview()
    }

    private func spans(of match: SearchMatch) -> [TokenSpan] {
        askForColors(of: match.path)
        return colors[match.path]?[match.line - 1] ?? ExcerptColors.spans(ofLine: match.text, path: match.path)
    }

    private func askForColors(of path: String) {
        guard colors[path] == nil, let file = root()?.appendingPathComponent(path) else { return }
        colors[path] = [:]
        var lines: [Int: String] = [:]
        for case .match(let match) in rows where match.path == path { lines[match.line - 1] = match.text }
        coloring = Task { [weak self, before = coloring, lines] in
            await before?.value
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { ExcerptColors.spans(of: file, path: path, lines: lines) }.value
            guard !Task.isCancelled, !found.isEmpty, let self else { return }
            colors[path] = found
            let shown = table.rows(in: table.visibleRect)
            let changed = IndexSet((shown.lowerBound..<shown.upperBound).filter { if case .match(let match) = self.rows[$0] { match.path == path } else { false } })
            table.reloadData(forRowIndexes: changed, columnIndexes: [0])
        }
    }

    /// The file around the chosen line.
    private func showPreview() {
        openButton.isEnabled = rows.indices.contains(table.selectedRow)
        guard isOpen, rows.indices.contains(table.selectedRow) else { preview?.code.view.isHidden = true; return }
        if preview == nil, let made = makePreview() {
            preview = made
            let view = made.code.view
            view.translatesAutoresizingMaskIntoConstraints = false
            previewPane.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: previewPane.topAnchor), view.bottomAnchor.constraint(equalTo: previewPane.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: previewPane.leadingAnchor), view.trailingAnchor.constraint(equalTo: previewPane.trailingAnchor),
            ])
        }
        preview?.code.view.isHidden = false
        switch rows[table.selectedRow] {
        case .file(let path): preview?.show(ChangedFile(path: path, status: .unchanged), line: 1)
        case .match(let match): preview?.show(ChangedFile(path: match.path, status: .unchanged), line: match.line, marking: options.isRegex ? nil : query?.text)
        }
    }

    private func showState() {
        statusLabel.textColor = if case .failed = state { .systemRed } else { .secondaryLabelColor }
        statusLabel.stringValue = switch state {
        case .idle: "All files that git does not ignore"
        case .searching: "Searching\u{2026}"
        case .nothing: "No results"
        case .failed(let message): message
        case .found(_, _, hasMore: true): "\(Self.limit)+ matches"
        case .found(0, _, _): "\(rows.count) \(rows.count == 1 ? "file name" : "file names")"
        case .found(let count, let files, _): "\(count) \(count == 1 ? "match" : "matches") in \(files) \(files == 1 ? "file" : "files")"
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
            if state != .searching { openSelected(nil) }
        case #selector(NSResponder.cancelOperation(_:)): close(restoringFocus: true)
        default: return false
        }
        return true
    }

    private func move(by step: Int) {
        let row = table.selectedRow + step
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        showPreview()
    }

    @objc private func clicked(_ sender: Any?) { if table.clickedRow >= 0 { showPreview() } }

    @objc private func openSelected(_ sender: Any?) {
        guard rows.indices.contains(table.selectedRow) else { return }
        switch rows[table.selectedRow] {
        case .match(let match): onOpen(match)
        case .file(let path): onOpenFile(path)
        }
    }
}

extension SearchPanel: NSTableViewDataSource, NSTableViewDelegate {
    private static let cell = NSUserInterfaceItemIdentifier("SearchResultCell")

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SearchRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cell, owner: nil) as? SearchResultCell ?? SearchResultCell(identifier: Self.cell)
        switch rows[row] {
        case .file(let path): cell.show(path: path, query)
        case .match(let match): cell.show(match, text: Self.excerpt(of: match.text, spans(of: match), for: query, columns: Int(tableView.bounds.width * 0.7) / 8))
        }
        return cell
    }

    /// The text of a result with the matches marked; it begins later when the first match would be past `columns` characters.
    /// `spans` belong to the whole text.
    static func excerpt(of text: String, _ spans: [TokenSpan] = [], for query: SearchQuery?, columns: Int) -> NSAttributedString {
        var line = String(text.drop { $0.isWhitespace })
        // How far a place in the text is to the left in what is shown.
        var shift = text.utf16.count - line.utf16.count
        if let first = query?.ranges(in: line).first {
            let before = line.distance(from: line.startIndex, to: first.lowerBound)
            let end = before + line.distance(from: first.lowerBound, to: first.upperBound)
            if end > columns {
                let rest = line.dropFirst(max(0, before - columns / 2))
                shift += line.utf16.count - rest.utf16.count - 1
                line = "\u{2026}" + rest
            }
        }
        // By scalar, not by character: a space can carry a combining mark, and the lengths must stay the same.
        var shown = ""
        for scalar in line.unicodeScalars { shown.unicodeScalars.append(scalar.properties.isWhitespace ? " " : scalar) }
        let font = NSFont(name: Theme.codeFont().fontName, size: 13) ?? Theme.codeFont(), style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString(string: shown, attributes: [.font: font, .foregroundColor: Theme.text, .paragraphStyle: style])
        let first = line.hasPrefix("\u{2026}") ? 1 : 0
        for span in spans {
            let from = max(first, span.utf16Range.lowerBound - shift), to = min(result.length, span.utf16Range.upperBound - shift)
            if from < to, let color = Theme.color(for: span.kind) { result.addAttribute(.foregroundColor, value: color, range: NSRange(from..<to)) }
        }
        // Looked up in the line before its tabs became spaces; both have the same length.
        for range in query?.ranges(in: line) ?? [] {
            result.addAttributes([.backgroundColor: Theme.match, .font: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)],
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

/// The line at the left, the file and the number at the right; for a file its name and its folder.
private final class SearchResultCell: NSTableCellView {
    private let icon = NSImageView()
    private let lineField = NSTextField(labelWithString: "")
    private var lineStart: NSLayoutConstraint!
    private let placeField = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        lineField.lineBreakMode = .byTruncatingTail
        placeField.font = .systemFont(ofSize: 12)
        placeField.textColor = .secondaryLabelColor
        placeField.lineBreakMode = .byTruncatingMiddle
        placeField.alignment = .right
        for field in [icon, lineField, placeField] as [NSView] {
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
            field.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        lineField.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        lineField.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        placeField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lineStart = lineField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        NSLayoutConstraint.activate([
            lineStart,
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: FileIcons.size),
            placeField.leadingAnchor.constraint(equalTo: lineField.trailingAnchor, constant: 16),
            placeField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            placeField.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.45),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A line break in a name must not push the rest out of sight.
    private static func oneLine(_ name: String) -> String { String(name.map { $0.isNewline ? "\u{21B5}" : $0 }) }

    func show(path: String, _ query: SearchQuery?) {
        let name = Self.oneLine((path as NSString).lastPathComponent)
        icon.image = FileIcons.image(of: path)
        lineStart.constant = 36
        let text = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        for range in query?.ranges(in: name) ?? [] { text.addAttribute(.backgroundColor, value: Theme.match, range: NSRange(range, in: name)) }
        lineField.attributedStringValue = text
        placeField.stringValue = Self.oneLine((path as NSString).deletingLastPathComponent)
        toolTip = path
    }

    func show(_ match: SearchMatch, text: NSAttributedString) {
        icon.image = nil
        lineStart.constant = 14
        lineField.attributedStringValue = text
        placeField.stringValue = "\(Self.oneLine((match.path as NSString).lastPathComponent)) \(match.line)"
        toolTip = "\(match.path):\(match.line)"
    }
}
