import AppKit
import VibeDiffCore

/// The open files while Control is held, the last one first, as WebStorm's Switcher. The keyboard stays where it is.
final class FileSwitcher: NSView {
    private static let rowHeight: CGFloat = 28
    private static let width: CGFloat = 460
    let table = NSTableView()
    private(set) var rows: [FilterListView.Row] = []
    var isOpen: Bool { superview != nil }
    var onChoose: (_ id: String) -> Void = { _ in }
    var selected: String? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil }
    private var height: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        let box = NSBox(), title = NSTextField(labelWithString: "Open Files"), content = NSView()
        let scroll = FloatingPanel.style(table, label: "Open files")
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        box.contentView = content
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow?.shadowBlurRadius = 18
        shadow?.shadowOffset = NSSize(width: 0, height: -6)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        scroll.autohidesScrollers = true
        for (view, parent) in [(box, self), (title, content), (scroll, content)] as [(NSView, NSView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        height = scroll.heightAnchor.constraint(equalToConstant: 0)
        height.priority = NSLayoutConstraint.Priority(200)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor), box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 10), title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6), scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor), height,
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseDown(with event: NSEvent) {}

    func show(_ rows: [FilterListView.Row], selecting row: Int, over host: NSView) {
        self.rows = rows
        if !isOpen {
            translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(self)
            let width = widthAnchor.constraint(equalToConstant: Self.width)
            width.priority = NSLayoutConstraint.Priority(200)
            NSLayoutConstraint.activate([
                width, centerXAnchor.constraint(equalTo: host.centerXAnchor), centerYAnchor.constraint(equalTo: host.centerYAnchor),
                leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 16), topAnchor.constraint(greaterThanOrEqualTo: host.topAnchor, constant: 16),
            ])
        }
        height.constant = CGFloat(rows.count) * Self.rowHeight
        table.reloadData()
        select(row)
    }

    func move(_ step: Int) { if !rows.isEmpty { select((table.selectedRow + step + rows.count) % rows.count) } }

    private func select(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func close() { removeFromSuperview() }

    @objc private func clicked(_ sender: Any?) { if rows.indices.contains(table.clickedRow) { onChoose(rows[table.clickedRow].id) } }
}

extension FileSwitcher: NSTableViewDataSource, NSTableViewDelegate {
    private static let cell = NSUserInterfaceItemIdentifier("FileSwitcherCell")

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FilterListRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cell, owner: nil) as? FilterListCell ?? FilterListCell(identifier: Self.cell, twoLines: false)
        cell.show(rows[row], FilterMatch(index: 0, titleRanges: [], detailRanges: []), hasMenu: false, remove: nil)
        return cell
    }
}

// MARK: Control-Tab

extension ProjectWindowController {
    /// Events of the window, before anything else gets them; true when it was for the switcher.
    func handleSwitcher(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .shift, .command, .option])
        if event.type == .keyDown, event.keyCode == 48, flags.subtracting(.shift) == .control {
            guard window?.attachedSheet == nil else { return false }
            let step = flags.contains(.shift) ? -1 : 1
            if switcher.isOpen { switcher.move(step) } else { openSwitcher(step) }
            return true
        }
        guard switcher.isOpen else { return false }
        switch event.type {
        case .flagsChanged:
            if !flags.contains(.control) { chooseSwitched(switcher.selected) }
            return false
        case .keyDown:
            switch event.keyCode {
            case 125: switcher.move(1)
            case 126: switcher.move(-1)
            case 36, 76: chooseSwitched(switcher.selected)
            case 53: switcher.close()
            case 51: closeSwitched()
            default: break
            }
            return true
        default: return false
        }
    }

    private var switcherRows: [FilterListView.Row] {
        fileTabs.recent.map { tab in
            let path = tab.path as NSString, past = tab.past?.revision.map { " \($0.label)" } ?? ""
            return .init(id: tab.id, title: path.lastPathComponent + past, detail: path.deletingLastPathComponent,
                         color: tab.past == nil ? model.allChanges.first { $0.path == tab.path }.flatMap { FileMark($0) }?.color : nil, icon: .file(tab.path))
        }
    }

    private func openSwitcher(_ step: Int) {
        let rows = switcherRows
        guard !rows.isEmpty, let content = window?.contentView else { return NSSound.beep() }
        dropdown?.close()
        for floating in [finder, searchPanel] as [FloatingPanel] { floating.close(restoringFocus: true) }
        switcher.onChoose = { [weak self] in self?.chooseSwitched($0) }
        // Behind a pull request the first one is where to go.
        switcher.show(rows, selecting: step < 0 ? rows.count - 1 : fileTabs.isReviewShown ? 0 : min(1, rows.count - 1), over: content)
    }

    private func chooseSwitched(_ id: String?) {
        switcher.close()
        if let id { fileTabs.choose(id) }
    }

    private func closeSwitched() {
        guard let id = switcher.selected, let content = window?.contentView else { return }
        let row = switcher.table.selectedRow
        fileTabs.close(id)
        let rows = switcherRows
        if rows.isEmpty { switcher.close() } else { switcher.show(rows, selecting: min(row, rows.count - 1), over: content) }
    }
}
