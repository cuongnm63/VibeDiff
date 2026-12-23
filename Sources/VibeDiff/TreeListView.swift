import AppKit
import VibeDiffCore

/// A row of the files, the changes or the scripts. The lists hand over the rows that are visible; there is no object per file.
struct TreeRow: Equatable {
    enum Kind: Equatable { case folder(isOpen: Bool), leaf }

    var id: String
    var name: String
    var depth = 0
    var kind = Kind.leaf
    var symbol: String?
    var icon: FileIcon?
    var mark: FileMark?
    /// At the right end: for folders how many files, in a list of files their folder.
    var trailing = ""
    var toolTip = ""
    /// A folder with changes inside, or a script that runs.
    var isMarked = false
    /// Room for the mark, so that names line up.
    var hasDot = false
    /// nil: no box to check.
    var check: NSControl.StateValue?
    /// What the box does, for VoiceOver.
    var checkLabel = "Commit"

    var isFolder: Bool { kind != .leaf }

    /// A deleted file and a new folder can have the same path.
    static func folderID(_ path: String) -> String { path + "/" }
    /// The project itself, above all others.
    static let rootID = folderID("")
    static func folderPath(_ id: String) -> String { String(id.dropLast()) }
}

final class TreeListView: NSView {
    private static let cell = NSUserInterfaceItemIdentifier("TreeCell")

    private(set) var rows: [TreeRow] = []
    /// Opens or closes a folder.
    var onToggle: (String) -> Void = { _ in }
    /// A click or Return on a leaf.
    var onOpen: (TreeRow) -> Void = { _ in }
    /// A click on a row's box, or Space where there is one.
    var onCheck: (String) -> Void = { _ in }
    /// The keyboard moved to a leaf.
    var onMove: (TreeRow) -> Void = { _ in }

    var onMenu: (TreeRow) -> NSMenu? = { _ in nil }
    /// Command-Delete on the selected rows.
    var onDelete: (([TreeRow]) -> Void)?
    /// Return is for what the list is part of, such as a question; Space and a click still work on the row.
    var onReturn: (() -> Void)?
    /// One click selects, also a folder, and two open.
    var opensOnDoubleClick = false
    var allowsMultipleSelection: Bool {
        get { table.allowsMultipleSelection }
        set { table.allowsMultipleSelection = newValue }
    }

    let table = TreeTable()
    let scrollView = NSScrollView()
    private var applying = false
    /// What the longest name needs.
    private var widest: CGFloat = 0

    init(label: String) {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tree"))
        column.maxWidth = .greatestFiniteMagnitude
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.headerView = nil
        table.rowHeight = TreeCell.rowHeight
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.doubleAction = #selector(doubleClicked(_:))
        table.setAccessibilityLabel(label)
        table.onMenu = { [weak self] row in self.flatMap { $0.rows.indices.contains(row) ? $0.onMenu($0.rows[row]) : nil } }
        table.onKey = { [weak self] in self?.handle($0) ?? false }
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var selectedRows: [TreeRow] { table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } }

    /// What a context menu is about: all selected rows if `row` is one of them.
    func rows(with row: TreeRow) -> [TreeRow] { selectedRows.contains { $0.id == row.id } ? selectedRows : [row] }

    var selectedRow: TreeRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    /// Keeps the selected rows by their ids, and where the user scrolled.
    func show(_ new: [TreeRow]) {
        guard new != rows else { return }
        let selected = Set(selectedRows.map(\.id))
        let origin = scrollView.contentView.bounds.origin
        let old = rows
        rows = new
        applying = true
        replace(old)
        fitNames()
        table.selectRowIndexes(selected.isEmpty ? [] : IndexSet(rows.indices.filter { selected.contains(rows[$0].id) }), byExtendingSelection: false)
        applying = false
        scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(NSRect(origin: origin, size: scrollView.contentView.bounds.size)).origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Only what is between the rows that stay is taken out and put in: making all of them again takes a tenth of a second.
    private func replace(_ old: [TreeRow]) {
        let first = zip(old, rows).prefix { $0.id == $1.id }.count
        let last = zip(old.dropFirst(first).reversed(), rows.dropFirst(first).reversed()).prefix { $0.id == $1.id }.count
        table.beginUpdates()
        if old.count - last > first { table.removeRows(at: IndexSet(first..<(old.count - last))) }
        if rows.count - last > first { table.insertRows(at: IndexSet(first..<(rows.count - last))) }
        table.endUpdates()
        table.enumerateAvailableRowViews { view, index in
            if rows.indices.contains(index), view.numberOfColumns > 0 { (view.view(atColumn: 0) as? TreeCell)?.show(rows[index]) }
        }
    }

    /// As wide as the longest name, so that the list scrolls sideways and cuts none.
    private func fitNames() {
        var widest: CGFloat = 0, measured = 0
        // Measuring takes time: only rows that could be the widest, and not too many of them.
        for row in rows where measured < 300 && TreeCell.most(row) > widest {
            widest = max(widest, TreeCell.width(of: row))
            measured += 1
        }
        self.widest = widest
        fitColumn()
    }

    private func fitColumn() {
        let width = max(widest, scrollView.contentView.bounds.width)
        if let column = table.tableColumns.first, column.width != width { column.width = width }
    }

    override func layout() {
        super.layout()
        fitColumn()
    }

    /// Selects without opening; nil, or an id that is not shown, selects nothing. Returns whether the row was found.
    @discardableResult
    func select(_ id: String?, revealing: Bool) -> Bool {
        applying = true
        defer { applying = false }
        guard let id, let row = rows.firstIndex(where: { $0.id == id }) else {
            table.deselectAll(nil)
            return false
        }
        if table.selectedRowIndexes != IndexSet(integer: row) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        if revealing { table.scrollRowToVisible(row) }
        return true
    }

    func focus() { window?.makeFirstResponder(table) }

    /// To the middle, so that what is around it can be seen.
    func centerSelection() {
        guard table.selectedRow >= 0 else { return }
        let clip = scrollView.contentView, row = table.rect(ofRow: table.selectedRow)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: row.midY - clip.bounds.height / 2), size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    @objc private func clicked(_ sender: Any?) {
        let event = NSApp.currentEvent, row = table.clickedRow
        // Those add to the selection.
        if let event, !event.modifierFlags.isDisjoint(with: [.command, .shift]) { return }
        guard opensOnDoubleClick else { return activate(row) }
        if let event, rows.indices.contains(row), rows[row].isFolder,
           table.convert(event.locationInWindow, from: nil).x < TreeCell.arrowEnd(depth: rows[row].depth) { onToggle(rows[row].id) }
    }

    @objc private func doubleClicked(_ sender: Any?) { if opensOnDoubleClick { activate(table.clickedRow) } else { clicked(sender) } }

    private func activate(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        if rows[index].isFolder { onToggle(rows[index].id) } else { onOpen(rows[index]) }
    }

    private enum Key { static let left = 123, right = 124, enter = 36, keypadEnter = 76, space = 49, delete = 51 }

    private func handle(_ event: NSEvent) -> Bool {
        if let onDelete, Int(event.keyCode) == Key.delete, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            if !selectedRows.isEmpty { onDelete(selectedRows) }
            return true
        }
        if let onReturn, [Key.enter, Key.keypadEnter].contains(Int(event.keyCode)), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            onReturn()
            return true
        }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, let row = selectedRow else { return false }
        let index = table.selectedRow
        switch (Int(event.keyCode), row.kind) {
        case (Key.space, _) where row.check != nil: onCheck(row.id)
        case (Key.enter, _), (Key.keypadEnter, _), (Key.space, _): activate(index)
        case (Key.left, .folder(isOpen: true)), (Key.right, .folder(isOpen: false)): onToggle(row.id)
        case (Key.left, _):
            if let parent = rows[..<index].lastIndex(where: { $0.depth < row.depth }) { move(to: parent) }
        case (Key.right, .folder(isOpen: true)): move(to: index + 1)
        default: return false
        }
        return true
    }

    private func move(to row: Int) {
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
}

extension TreeCell {
    private static func width(_ text: String, _ size: CGFloat) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width) + 4 }
    /// All that is not text.
    private static func rest(_ row: TreeRow) -> CGFloat {
        arrowEnd(depth: row.depth) + 20 + (row.check == nil ? 0 : 24) + (row.hasDot ? 15 : 0) + (row.icon == nil && row.symbol == nil ? 0 : FileIcons.size + 5) + (row.trailing.isEmpty ? 0 : 9)
    }
    static func width(of row: TreeRow) -> CGFloat { rest(row) + width(row.name, fontSize) + (row.trailing.isEmpty ? 0 : width(row.trailing, trailingSize)) }
    /// No letter is wider than this.
    static func most(_ row: TreeRow) -> CGFloat { rest(row) + 4 + 17 * CGFloat(row.name.utf16.count + row.trailing.utf16.count) }
}

/// Offers its keys to the list first.
final class TreeTable: NSTableView {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onMenu: (Int) -> NSMenu? = { _ in nil }
    var onCopy: (() -> Void)?
    var onCut: (() -> Void)?
    var onPaste: (() -> Void)?
    var canPaste: () -> Bool = { false }

    @objc func copy(_ sender: Any?) { onCopy?() }
    @objc func cut(_ sender: Any?) { onCut?() }
    @objc func paste(_ sender: Any?) { if canPaste() { onPaste?() } }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): onCopy != nil && numberOfSelectedRows > 0
        case #selector(cut(_:)): onCut != nil && numberOfSelectedRows > 0
        case #selector(paste(_:)): canPaste()
        default: super.validateUserInterfaceItem(item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { onMenu(row(at: convert(event.locationInWindow, from: nil))) }

    override func keyDown(with event: NSEvent) {
        if !onKey(event) { super.keyDown(with: event) }
    }
}

extension TreeListView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cell, owner: nil) as? TreeCell ?? TreeCell(identifier: Self.cell)
        cell.show(rows[row])
        cell.onCheck = { [weak self] in self?.onCheck($0) }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { IslandRowView() }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { rows[row].name }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // A click is reported by the action, also one on the row that is already selected.
        guard !applying, NSApp.currentEvent?.type != .leftMouseDown, NSApp.currentEvent?.type != .leftMouseUp,
              table.numberOfSelectedRows == 1, let row = selectedRow, !row.isFolder else { return }
        onMove(row)
    }
}

/// What git says about a file, in WebStorm's colors.
enum FileMark: Equatable {
    case modified, added, untracked, deleted, renamed, conflicted

    init?(_ file: ChangedFile) {
        if file.isConflicted { self = .conflicted; return }
        switch file.status {
        case .modified: self = .modified
        case .added: self = file.isUntracked ? .untracked : .added
        case .deleted: self = .deleted
        case .renamed: self = .renamed
        case .unchanged: return nil
        }
    }

    var meaning: String {
        switch self {
        case .modified: "Modified"
        case .added: "Added"
        case .untracked: "New, not added to git yet"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .conflicted: "In conflict"
        }
    }

    var color: NSColor {
        switch self {
        case .modified, .renamed: Theme.modifiedFile
        case .added: Theme.addedFile
        case .untracked: Theme.untrackedFile
        case .deleted: Theme.deletedFile
        case .conflicted: Theme.conflictedFile
        }
    }
}

final class TreeCell: NSTableCellView {
    /// As the lists of WebStorm.
    static let fontSize: CGFloat = 14, trailingSize: CGFloat = 13, rowHeight: CGFloat = 26
    private static let indent: CGFloat = 16
    static func arrowEnd(depth: Int) -> CGFloat { 8 + CGFloat(depth) * indent + 13 }
    private let arrow = NSImageView()
    private let icon = NSImageView()
    let checkBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    var onCheck: (String) -> Void = { _ in }
    private let dot = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let trailingField = NSTextField(labelWithString: "")
    private var row = TreeRow(id: "", name: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        textField = nameField
        nameField.lineBreakMode = .byTruncatingMiddle
        arrow.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        trailingField.font = .systemFont(ofSize: Self.trailingSize)
        dot.symbolConfiguration = .init(pointSize: 7, weight: .regular)
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Running")
        checkBox.allowsMixedState = true
        checkBox.controlSize = .small
        checkBox.refusesFirstResponder = true
        checkBox.target = self
        checkBox.action = #selector(checked(_:))
        // By hand instead of constraints: opening a folder makes many of these at once.
        for view in [arrow, checkBox, dot, icon, nameField, trailingField] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        var x = 8 + CGFloat(row.depth) * Self.indent
        func place(_ view: NSView, _ width: CGFloat, _ height: CGFloat) {
            guard !view.isHidden else { return }
            // Labels are wider than what they say they are.
            view.frame = view.frame(forAlignmentRect: NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: width, height: height))
            x += width + 5
        }
        place(arrow, 10, 12)
        place(checkBox, 16, 16)
        place(dot, 10, 10)
        place(icon, FileIcons.size, FileIcons.size)
        place(nameField, ceil(nameField.intrinsicContentSize.width), ceil(nameField.intrinsicContentSize.height))
        place(trailingField, ceil(trailingField.intrinsicContentSize.width), ceil(trailingField.intrinsicContentSize.height))
    }

    func show(_ row: TreeRow) {
        guard row != self.row else { return }
        self.row = row
        needsLayout = true
        nameField.stringValue = String(row.name.map { $0.isNewline ? "\u{21B5}" : $0 })
        nameField.font = .systemFont(ofSize: Self.fontSize)
        trailingField.stringValue = row.trailing
        trailingField.isHidden = row.trailing.isEmpty
        if case .folder(let isOpen) = row.kind {
            arrow.image = NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: isOpen ? "Open" : "Closed")
        } else {
            arrow.image = nil
        }
        icon.image = row.icon.map(FileIcons.image) ?? row.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        icon.isHidden = icon.image == nil
        checkBox.isHidden = row.check == nil
        checkBox.state = row.check ?? .off
        checkBox.setAccessibilityLabel("\(row.checkLabel) \(row.name)")
        dot.isHidden = !row.hasDot
        dot.alphaValue = row.isMarked ? 1 : 0
        toolTip = [row.toolTip, row.mark?.meaning ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        setAccessibilityLabel([row.name, row.mark?.meaning ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        applyColors()
    }

    @objc private func checked(_ sender: Any?) {
        // What is shown follows the files, not the click.
        checkBox.state = row.check ?? .off
        onCheck(row.id)
    }

    // On the accent-colored selection of a focused list the colors would not be readable.
    override var backgroundStyle: NSView.BackgroundStyle { didSet { applyColors() } }

    private func applyColors() {
        let selected: NSColor? = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : nil
        nameField.textColor = selected ?? row.mark?.color ?? (row.isFolder && row.isMarked ? Theme.modifiedFile : .labelColor)
        trailingField.textColor = selected ?? .secondaryLabelColor
        arrow.contentTintColor = selected ?? .secondaryLabelColor
        icon.contentTintColor = selected ?? .secondaryLabelColor
        dot.contentTintColor = selected ?? .systemGreen
    }
}
