import AppKit
import VibeDiffCore

/// The slash commands from `initialize` that match what follows "/" at the start of the input; a child view above it.
/// The input keeps the keyboard: it moves the selection and completes.
final class SlashCommandMenu: NSView, NSTableViewDataSource, NSTableViewDelegate {
    /// An open menu is filtered again when the list changes.
    var commands: [SlashCommand] = [] {
        didSet { if commands != oldValue, !isHidden { show(typed) } }
    }
    /// Shown after the others, with the account that has them; read each time the menu opens.
    var elsewhere: () -> [SlashCommand] = { [] }
    private var others: [SlashCommand] = []
    private(set) var shown: [SlashCommand] = []
    private var typed = ""
    var onChoose: ((SlashCommand) -> Void)?

    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var heightConstraint: NSLayoutConstraint!
    private static let rowHeight: CGFloat = 22
    private static let visibleRows = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Commands whose name or an alias starts with `typed`, in the CLI's order, or else those with a later part that does: `task` finds `review-task`.
    func filter(_ typed: String) -> [SlashCommand] {
        let word = typed.lowercased()
        func begins(_ command: SlashCommand) -> Bool { ([command.name] + command.aliases).contains { $0.lowercased().hasPrefix(word) } }
        func hasPart(_ command: SlashCommand) -> Bool { command.name.lowercased().split { "-_:".contains($0) }.contains { $0.hasPrefix(word) } }
        let known = Set(commands.map(\.name)), all = commands + others.filter { !known.contains($0.name) }, first = all.filter(begins)
        return first.isEmpty ? all.filter(hasPart) : first
    }

    /// Shows the matches with an exact name or alias selected, else the first; hidden when nothing matches.
    func show(_ typed: String) {
        self.typed = typed
        if isHidden { others = elsewhere() }
        shown = filter(typed)
        table.reloadData()
        heightConstraint.constant = CGFloat(min(shown.count, Self.visibleRows)) * Self.rowHeight + 8
        isHidden = shown.isEmpty
        let word = typed.lowercased()
        let exact = shown.firstIndex { $0.name.lowercased() == word || $0.aliases.contains { $0.lowercased() == word } }
        if !shown.isEmpty { select(exact ?? 0) }
    }

    func close() {
        isHidden = true
    }

    var selected: SlashCommand? {
        shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil
    }

    func moveSelection(by step: Int) {
        guard !shown.isEmpty else { return }
        select(min(max(table.selectedRow + step, 0), shown.count - 1))
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func build() {
        wantsLayer = true
        isHidden = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.setAccessibilityLabel("Slash commands")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        heightConstraint = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            heightConstraint,
        ])
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.cardBackground.cgColor
        layer?.borderColor = ChatTheme.cardBorder.cgColor
    }

    @objc private func rowClicked(_ sender: Any?) {
        guard shown.indices.contains(table.clickedRow) else { return }
        onChoose?(shown[table.clickedRow])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("commandRow")
        let field = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField ?? {
            let field = NSTextField(labelWithString: "")
            field.identifier = identifier
            field.lineBreakMode = .byTruncatingTail
            field.cell?.truncatesLastVisibleLine = true
            return field
        }()
        field.attributedStringValue = Self.text(shown[row])
        field.toolTip = [shown[row].argumentHint, shown[row].description].filter { !$0.isEmpty }.joined(separator: "\n")
        return field
    }

    /// "/name" and, in grey, its aliases and description on one line; the argument hint is in the tooltip.
    private static func text(_ command: SlashCommand) -> NSAttributedString {
        let text = NSMutableAttributedString(string: "/" + command.name, attributes: [.font: ChatTheme.body, .foregroundColor: command.account == nil ? ChatTheme.text : ChatTheme.secondaryText])
        var rest = command.account.map { ["only the account \u{201C}\($0)\u{201D} has it"] } ?? []
        if !command.aliases.isEmpty { rest.append("(" + command.aliases.map { "/" + $0 }.joined(separator: ", ") + ")") }
        if !command.description.isEmpty { rest.append(command.description) }
        if !rest.isEmpty {
            text.append(NSAttributedString(string: "  " + rest.joined(separator: "  "), attributes: [
                .font: ChatTheme.small, .foregroundColor: ChatTheme.secondaryText,
            ]))
        }
        return text
    }
}
