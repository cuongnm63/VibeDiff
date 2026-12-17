import AppKit
import VibeDiffCore

/// The left pane: changed files grouped by folder. Selecting a row selects the file in the model.
final class ChangesViewController: NSViewController {
    private enum Row: Equatable {
        case header(String)
        case file(ChangedFile)
    }

    private static let fileCell = NSUserInterfaceItemIdentifier("ChangeFileCell")
    private static let headerCell = NSUserInterfaceItemIdentifier("ChangeHeaderCell")

    private let model: ProjectModel
    private let titleLabel = NSTextField(labelWithString: "Changes (0)")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: "No changes")
    private let table = NSTableView()
    private let scrollView = NSScrollView()
    private var rows: [Row] = []
    private var applying = false
    private var revealedPath: String?

    init(model: ProjectModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isSelectable = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("change"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.style = .plain
        table.floatsGroupRows = false
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let top = NSStackView(views: [titleLabel, errorLabel])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 4
        top.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 6, right: 12)

        let root = NSView()
        for subview in [top, scrollView, emptyLabel] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            errorLabel.widthAnchor.constraint(equalTo: top.widthAnchor, constant: -24),
            scrollView.topAnchor.constraint(equalTo: top.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),
        ])
        view = root
        update()
    }

    /// Called by the window controller after every model update.
    func update() {
        guard isViewLoaded else { return }
        titleLabel.stringValue = "Changes (\(model.files.count))"
        errorLabel.stringValue = model.displayedError ?? ""
        errorLabel.isHidden = model.displayedError == nil
        emptyLabel.stringValue = model.baseline == .uncommitted && model.hasCommitsSinceOpened
            ? "No uncommitted changes.\nChoose \u{201C}Since Opened\u{201D} at the top of the window to see what was committed since this window was opened."
            : "No changes"
        emptyLabel.isHidden = !model.files.isEmpty || model.displayedError != nil

        applying = true
        defer { applying = false }
        let newRows = model.groups.flatMap { group in [Row.header(group.title)] + group.files.map(Row.file) }
        if newRows != rows {
            let origin = scrollView.contentView.bounds.origin
            rows = newRows
            table.reloadData()
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        syncSelection()
    }

    func focus() {
        view.window?.makeFirstResponder(table)
    }

    private func syncSelection() {
        let wanted = rows.firstIndex { $0 == model.selection.map(Row.file) }
        if let wanted {
            if table.selectedRow != wanted {
                table.selectRowIndexes(IndexSet(integer: wanted), byExtendingSelection: false)
            }
            // Only a different file is scrolled into view; a rebuilt list keeps where the user scrolled.
            if revealedPath != model.selection?.path {
                revealedPath = model.selection?.path
                table.scrollRowToVisible(wanted)
            }
        } else {
            revealedPath = nil
            if table.selectedRow >= 0 { table.deselectAll(nil) }
        }
    }

    private static func letter(for status: ChangedFile.Status) -> (String, NSColor) {
        switch status {
        case .modified: ("M", .systemBlue)
        case .added: ("A", .systemGreen)
        case .deleted: ("D", .systemRed)
        case .renamed: ("R", .systemPurple)
        case .unchanged: ("", .labelColor)
        }
    }

    private static func tooltip(for file: ChangedFile) -> String {
        guard let oldPath = file.oldPath else { return file.path }
        return "\(oldPath) \u{2192} \(file.path)"
    }
}

extension ChangesViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .file = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let cell = tableView.makeView(withIdentifier: Self.headerCell, owner: nil) as? ChangeCellView
                ?? ChangeCellView(identifier: Self.headerCell, hasLetter: false)
            cell.nameField.stringValue = title
            cell.nameField.font = .systemFont(ofSize: 11, weight: .semibold)
            cell.nameField.textColor = .secondaryLabelColor
            cell.toolTip = title
            return cell
        case .file(let file):
            let cell = tableView.makeView(withIdentifier: Self.fileCell, owner: nil) as? ChangeCellView
                ?? ChangeCellView(identifier: Self.fileCell, hasLetter: true)
            let (letter, color) = Self.letter(for: file.status)
            cell.letterField.stringValue = letter
            cell.letterColor = color
            cell.nameField.stringValue = (file.path as NSString).lastPathComponent
            cell.nameField.font = .systemFont(ofSize: 12)
            cell.nameField.textColor = .labelColor
            cell.toolTip = Self.tooltip(for: file)
            return cell
        }
    }

    /// The file that is already selected can be chosen again: that ends a visit from a search.
    @objc private func clicked(_ sender: Any?) {
        if rows.indices.contains(table.clickedRow), case .file(let file) = rows[table.clickedRow] { model.selection = file }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applying else { return }
        let row = table.selectedRow
        guard row >= 0, case .file(let file) = rows[row] else { return }
        model.selection = file
    }
}

private final class ChangeCellView: NSTableCellView {
    let letterField = NSTextField(labelWithString: "")
    let nameField = NSTextField(labelWithString: "")
    var letterColor = NSColor.labelColor {
        didSet { applyLetterColor() }
    }

    // On the accent-colored selection of a focused list the status color would not be readable.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyLetterColor() }
    }

    private func applyLetterColor() {
        letterField.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : letterColor
    }

    init(identifier: NSUserInterfaceItemIdentifier, hasLetter: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        textField = nameField
        letterField.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for field in [letterField, nameField] { field.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(nameField)
        if hasLetter {
            addSubview(letterField)
            NSLayoutConstraint.activate([
                letterField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                letterField.centerYAnchor.constraint(equalTo: centerYAnchor),
                letterField.widthAnchor.constraint(equalToConstant: 12),
                nameField.leadingAnchor.constraint(equalTo: letterField.trailingAnchor, constant: 8),
            ])
        } else {
            nameField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12).isActive = true
        }
        NSLayoutConstraint.activate([
            nameField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
