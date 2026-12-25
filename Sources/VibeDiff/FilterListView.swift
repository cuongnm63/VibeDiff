import AppKit
import VibeDiffCore

/// A list that typing filters, without an input field: the typed text shows above it. It holds the keyboard itself.
final class FilterListView: NSView {
    struct Row: Equatable {
        var id: String
        var title: String
        var detail = ""
        var toolTip = ""
        var trailing = ""
        var isCurrent = false
        var isMissing = false
        var color: NSColor?
        var icon: FileIcon?
        /// The title is code of this language, and `name` is what it is about.
        var code: Code?
        var depth = 0
        /// For a folder: whether it is open.
        var isOpen: Bool?
        /// In a color, before `trailing`: what a pull would bring.
        var news = ""
        var symbol: String?
    }

    struct Code: Equatable {
        let language: Language?
        let name: String
    }

    /// Rows of code: none is marked until the pointer or an arrow key goes to it, and the mark leaves the colors readable.
    var holdsCode = false { didSet { if holdsCode { marksOnlyPointed = true } } }
    /// No row is marked until the pointer or an arrow key goes to it, or something is typed.
    var marksOnlyPointed = false
    /// The pointer went to a row, or left them.
    var onHover: (_ row: Int) -> Void = { _ in }
    /// Keeps the mark while the pointer is on what `onHover` opened.
    var keepsMark = false
    /// Takes over the menu of a row that was clicked.
    var onClickMenu: ((_ row: Int) -> Void)?

    var rows: [Row] = [] {
        didSet {
            guard rows != oldValue, tree == nil || !typed.isEmpty else { return }
            refilter(keeping: selected(in: oldValue))
        }
    }
    /// Shown in place of `rows` while nothing is typed: the same in folders. Set it after `rows`.
    var tree: [Row]? {
        didSet {
            guard tree != oldValue, typed.isEmpty else { return }
            refilter(keeping: selected(in: oldValue ?? rows))
        }
    }
    /// A folder was clicked, or opened or closed with a key.
    var onToggle: (Row) -> Void = { _ in }
    private var active: [Row] { typed.isEmpty ? tree ?? rows : rows }

    /// `matches` still belongs to the old rows.
    private func selected(in old: [Row]) -> String? {
        guard matches.indices.contains(table.selectedRow), old.indices.contains(matches[table.selectedRow].index) else { return nil }
        return old[matches[table.selectedRow].index].id
    }
    /// Shown when there are no rows at all.
    /// Shown where the typed text goes, for a list that nobody knows can be filtered.
    var hint = "" { didSet { showTyped() } }
    /// Return alone keeps what is chosen, as in a field, and does not go to another one.
    var startsAtCurrent = false
    var emptyText = "" { didSet { showMessage(); onResize() } }
    var onChoose: (Row) -> Void = { _ in }
    var onCancel: () -> Void = {}
    /// Allows removing rows, from the context menu and with a button on missing ones.
    var onRemove: ((Row) -> Void)?
    /// What a click on a row opens, with either button, and the right arrow key; Return still chooses.
    var onMenu: ((Row) -> NSMenu?)?
    /// A list that a dropdown shows beside the row, below the actions given with it, in place of the menu.
    var onSide: ((Row) -> (actions: NSMenu, list: FilterListView)?)?
    /// Only with the right button.
    var contextMenu: ((Row) -> [MenuAction])?
    var popUpMenu: (NSMenu, NSPoint, NSView) -> Void = { $0.popUp(positioning: nil, at: $1, in: $2) }
    var onResize: () -> Void = {}

    private(set) var typed = "" { didSet { typedChanged() } }
    private(set) var matches: [FilterMatch] = []
    /// What Return chooses while no row is marked.
    private var usual = 0
    var shown: [Row] { let active = active; return matches.map { active[$0.index] } }
    var selected: Row? { matches.indices.contains(table.selectedRow) ? active[matches[table.selectedRow].index] : nil }

    let table: NSTableView = FilterTable()
    private let scroll = NSScrollView()
    private let typedLabel = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")
    private var typedHeight: NSLayoutConstraint!
    private let rowHeight: CGFloat

    /// `twoLines` puts the detail below the title.
    init(twoLines: Bool, label: String) {
        rowHeight = twoLines ? 50 : 28
        self.twoLines = twoLines
        super.init(frame: .zero)
        build(label)
    }

    private let twoLines: Bool

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func build(_ label: String) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = rowHeight
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.setAccessibilityLabel(label)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        typedLabel.font = .systemFont(ofSize: 13, weight: .medium)
        typedLabel.lineBreakMode = .byTruncatingHead
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.maximumNumberOfLines = 3
        message.lineBreakMode = .byTruncatingTail
        message.cell?.wraps = true
        for view in [scroll, typedLabel, message] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            addSubview(view)
        }
        typedHeight = typedLabel.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            typedHeight,
            typedLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            typedLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            typedLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: typedLabel.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        showMessage()
    }

    /// The height that shows up to `count` rows.
    func fittingHeight(rows count: Int) -> CGFloat {
        8 + typedHeight.constant + CGFloat(max(rows.isEmpty && emptyText.count > 40 ? 3 : 1, min(matches.count, count))) * rowHeight
    }

    /// What the longest row needs to be shown in full.
    var neededWidth: CGFloat {
        func width(_ text: String, _ size: CGFloat) -> CGFloat { text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width) + 12 }
        return shown.prefix(300).map { row in
            60 + CGFloat(row.depth) * 16 + (row.icon == nil && row.symbol == nil ? 0 : 24) + max(width(row.title, 13), twoLines ? width(row.detail, 11) : 0)
                + (twoLines ? 0 : width(row.detail, 11)) + width(row.trailing, 11) + width(row.news, 12) + (onMenu == nil ? 0 : 18)
        }.max() ?? 0
    }

    // MARK: Filtering

    private func typedChanged() {
        showTyped()
        refilter(keeping: nil)
        if let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: "\(typed), \(matches.count)"]) }
    }

    private func showTyped() {
        typedLabel.stringValue = typed.isEmpty ? hint : typed
        typedLabel.textColor = typed.isEmpty ? .tertiaryLabelColor : .labelColor
        typedHeight.constant = typed.isEmpty && hint.isEmpty ? 0 : 22
    }

    private func refilter(keeping id: String?) {
        matches = FilterMatch.filter(active.map { ($0.title, $0.detail) }, by: typed)
        table.reloadData()
        let kept = id.flatMap { id in shown.firstIndex { $0.id == id && !$0.isMissing } }
        // With nothing typed, Return alone goes to another entry than the current one.
        let first = typed.isEmpty ? shown.firstIndex { $0.isCurrent == startsAtCurrent && !$0.isMissing && $0.isOpen == nil } : nil
        usual = first ?? 0
        if matches.isEmpty || marksOnlyPointed && typed.isEmpty && kept == nil { table.deselectAll(nil) } else { select(kept ?? first ?? 0) }
        showMessage()
        onResize()
    }

    private func showMessage() {
        message.stringValue = rows.isEmpty ? emptyText : "No matches"
        message.isHidden = !matches.isEmpty
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func clearFilter() { if !typed.isEmpty { typed = "" } }

    // MARK: The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if marksOnlyPointed { PointerArea.add(to: self, [.mouseMoved, .mouseEnteredAndExited, .activeAlways]) }
    }

    override func mouseMoved(with event: NSEvent) { hover(table.row(at: table.convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { hover(-1) }

    func hover(_ row: Int) {
        onHover(row)
        guard row != table.selectedRow, row >= 0 || !keepsMark else { return }
        if row < 0 { table.deselectAll(nil) } else { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
    }

    // MARK: Keys and clicks

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        NSCursor.setHiddenUntilMouseMoves(true)
        interpretKeyEvents([event])
    }

    // Without these the menu's commands would go on to the chat or the terminal behind a dropdown.
    @objc func paste(_ sender: Any?) { paste(from: .general) }

    func paste(from pasteboard: NSPasteboard) {
        if let text = pasteboard.string(forType: .string) { insertText(String(text.prefix(200))) }
    }
    @objc func cut(_ sender: Any?) {}
    @objc func copy(_ sender: Any?) {}
    override func selectAll(_ sender: Any?) {}

    override func insertText(_ insertString: Any) {
        guard let text = insertString as? String else { return }
        let clean = text.filter { !$0.isNewline && $0 != "\t" }
        // A space alone filters nothing.
        if !clean.isEmpty, !(typed.isEmpty && clean.allSatisfy(\.isWhitespace)) { typed += clean }
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(moveDown(_:)): move(by: 1)
        case #selector(moveUp(_:)): move(by: -1)
        case #selector(pageDown(_:)), #selector(scrollPageDown(_:)): move(by: visibleRows)
        case #selector(pageUp(_:)), #selector(scrollPageUp(_:)): move(by: -visibleRows)
        case #selector(scrollToBeginningOfDocument(_:)), #selector(moveToBeginningOfDocument(_:)): move(by: -matches.count)
        case #selector(scrollToEndOfDocument(_:)), #selector(moveToEndOfDocument(_:)): move(by: matches.count)
        case #selector(insertNewline(_:)): choose(table.selectedRow < 0 ? usual : table.selectedRow)
        case #selector(moveRight(_:)): moveSideways(opens: true)
        case #selector(moveLeft(_:)): moveSideways(opens: false)
        case #selector(deleteBackward(_:)): if !typed.isEmpty { typed.removeLast() }
        case #selector(deleteWordBackward(_:)), #selector(deleteToBeginningOfLine(_:)): clearFilter()
        case #selector(cancelOperation(_:)): if typed.isEmpty { onCancel() } else { clearFilter() }
        default: break
        }
    }

    private var visibleRows: Int { max(1, Int(scroll.contentView.bounds.height / rowHeight) - 1) }

    /// To the right into a folder, to the left out of it.
    private func moveSideways(opens: Bool) {
        guard let row = selected else { return }
        let shown = shown, index = table.selectedRow
        if let isOpen = row.isOpen, isOpen != opens { return onToggle(row) }
        if opens { row.isOpen == nil ? openSelectedMenu() : move(by: 1) } else if let parent = shown[..<index].lastIndex(where: { $0.depth < row.depth }) { select(parent) }
    }

    private func move(by step: Int) {
        guard !matches.isEmpty else { return }
        select(min(max(table.selectedRow + step, 0), matches.count - 1))
    }

    @objc private func clicked(_ sender: Any?) {
        let row = table.clickedRow
        if let onClickMenu, menu(ofRow: row) != nil { return onClickMenu(row) }
        if !openMenu(row) { choose(row) }
    }

    func menu(ofRow row: Int) -> NSMenu? { matches.indices.contains(row) ? onMenu?(active[matches[row].index]) : nil }

    func side(ofRow row: Int) -> (actions: NSMenu, list: FilterListView)? { matches.indices.contains(row) ? onSide?(active[matches[row].index]) : nil }

    func openSelectedMenu() { openMenu(table.selectedRow) }

    @discardableResult
    func openMenu(_ row: Int) -> Bool {
        guard let menu = menu(ofRow: row) else { return false }
        let frame = table.rect(ofRow: row)
        popUpMenu(menu, NSPoint(x: frame.maxX - 8, y: frame.minY), table)
        return true
    }

    private func choose(_ row: Int) {
        guard matches.indices.contains(row) else { return }
        let chosen = active[matches[row].index]
        if chosen.isOpen != nil { return onToggle(chosen) }
        if chosen.isMissing { NSSound.beep() } else { onChoose(chosen) }
    }

    @objc fileprivate func removeClicked(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String, let row = rows.first(where: { $0.id == id }) { onRemove?(row) }
    }
}

extension FilterListView: NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private static let cell = NSUserInterfaceItemIdentifier("FilterListCell")

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = FilterListRowView()
        if holdsCode { view.color = Theme.hoveredCode }
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cell, owner: nil) as? FilterListCell
            ?? FilterListCell(identifier: Self.cell, twoLines: twoLines)
        let match = matches[row], shown = active[match.index]
        cell.show(shown, match, hasMenu: onMenu != nil && shown.isOpen == nil, remove: shown.isMissing ? onRemove : nil)
        return cell
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard matches.indices.contains(table.clickedRow) else { return }
        let row = active[matches[table.clickedRow].index]
        for items in [onMenu?(row)?.items, contextMenu.map { MenuAction.menu($0(row)).items }].compactMap(\.self) {
            menu.autoenablesItems = false
            for item in items {
                item.menu?.removeItem(item)
                menu.addItem(item)
            }
        }
        guard onRemove != nil, row.isOpen == nil else { return }
        let item = NSMenuItem(title: "Remove from List", action: #selector(removeClicked(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = row.id
        menu.addItem(item)
    }
}

/// Beside a dropdown it is in a panel that never has the keyboard, where a first click would only count as one for the window.
private final class FilterTable: NSTableView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FilterListRowView: NSTableRowView {
    var color = Theme.selection

    override func drawSelection(in dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0), xRadius: 5, yRadius: 5).fill()
    }
}

final class FilterListCell: NSTableCellView {
    private let check = NSImageView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let trailing = NSTextField(labelWithString: "")
    private let news = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private var remove: (() -> Void)?
    private var leading: NSLayoutConstraint!

    init(identifier: NSUserInterfaceItemIdentifier, twoLines: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        check.contentTintColor = .secondaryLabelColor
        check.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Has a menu")
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingMiddle
        trailing.font = .systemFont(ofSize: 12)
        trailing.textColor = .secondaryLabelColor
        news.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        news.textColor = Theme.news
        removeButton.controlSize = .small
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeClicked(_:))
        removeButton.refusesFirstResponder = true

        let texts = NSStackView(views: [title, detail])
        texts.orientation = twoLines ? .vertical : .horizontal
        texts.alignment = twoLines ? .leading : .firstBaseline
        texts.spacing = twoLines ? 1 : 8
        let stack = NSStackView(views: [check, icon, texts, news, trailing, chevron, removeButton])
        stack.spacing = 8
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(400), for: .horizontal)
        detail.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(300), for: .horizontal)
        title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        detail.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        texts.setHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        leading = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            check.widthAnchor.constraint(equalToConstant: 12),
            icon.widthAnchor.constraint(equalToConstant: FileIcons.size),
            leading,
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: FilterListView.Row, _ match: FilterMatch, hasMenu: Bool, remove: ((FilterListView.Row) -> Void)?) {
        // The place of the mark is kept, so titles line up.
        check.image = row.isOpen.map { NSImage(systemSymbolName: $0 ? "chevron.down" : "chevron.right", accessibilityDescription: $0 ? "Open" : "Closed") }
            ?? NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Current")
        check.alphaValue = row.isCurrent || row.isOpen != nil ? 1 : 0
        check.isHidden = row.icon != nil
        icon.image = row.icon.map(FileIcons.image) ?? row.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        icon.isHidden = icon.image == nil
        leading.constant = 12 + CGFloat(row.depth) * 16
        title.lineBreakMode = row.code == nil ? .byTruncatingMiddle : .byTruncatingTail
        title.attributedStringValue = row.code.map { Self.text(row.title, $0, match.titleRanges) } ?? Self.text(row.title, match.titleRanges, .systemFont(ofSize: 14), row.isMissing ? .tertiaryLabelColor : row.color ?? .labelColor)
        detail.attributedStringValue = Self.text(row.detail, match.detailRanges, .systemFont(ofSize: 12), row.isMissing ? .tertiaryLabelColor : .secondaryLabelColor)
        detail.isHidden = row.detail.isEmpty
        trailing.stringValue = row.isMissing ? "Not found" : row.trailing
        trailing.isHidden = trailing.stringValue.isEmpty
        news.stringValue = row.news
        news.isHidden = row.news.isEmpty
        news.setAccessibilityLabel(row.news.isEmpty ? nil : "\(row.news.filter(\.isNumber)) new commits to pull")
        chevron.isHidden = !hasMenu
        removeButton.isHidden = remove == nil
        self.remove = remove.map { remove in { remove(row) } }
        toolTip = [row.title, row.toolTip.isEmpty ? row.detail : row.toolTip].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @objc private func removeClicked(_ sender: Any?) { remove?() }

    private static func text(_ text: String, _ code: FilterListView.Code, _ ranges: [NSRange]) -> NSAttributedString {
        let font = NSFont(name: Theme.codeFont().fontName, size: 13) ?? Theme.codeFont(), style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: Theme.text, .paragraphStyle: style])
        let length = result.length
        for span in code.language.flatMap({ SyntaxTree(TextLines(text), language: $0) })?.spans(in: 0..<1).first ?? [] where span.utf16Range.upperBound <= length {
            if let color = Theme.color(for: span.kind) { result.addAttribute(.foregroundColor, value: color, range: NSRange(span.utf16Range)) }
        }
        let pattern = "(?<![\\w$])" + NSRegularExpression.escapedPattern(for: code.name) + "(?![\\w$])"
        for found in (try? NSRegularExpression(pattern: pattern))?.matches(in: text, range: NSRange(location: 0, length: length)) ?? [] {
            result.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: found.range)
        }
        for range in ranges { result.addAttribute(.backgroundColor, value: Theme.match, range: range) }
        return result
    }

    private static func text(_ text: String, _ ranges: [NSRange], _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        for range in ranges {
            result.addAttributes([.backgroundColor: Theme.match, .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)], range: range)
        }
        return result
    }
}
