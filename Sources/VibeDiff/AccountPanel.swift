import AppKit
import VibeDiffCore

/// The accounts, below their button: a click chooses one, and beside each are buttons to rename and to remove it.
final class AccountPanel: NSPanel {
    struct Choice {
        /// nil: what the shell has, which cannot be renamed or removed.
        let account: ClaudeAccount?
        /// Who is logged in.
        var login = ""
        var isCurrent = false
        var name: String { account?.name ?? ClaudeAccounts.defaultName }
    }

    private static let width: CGFloat = 250, padding: CGFloat = 6
    private(set) var rows: [AccountRow] = []
    let addButton = AddButton("Add Account")
    var onChoose: (ClaudeAccount?) -> Void = { _ in }
    var onRename: (ClaudeAccount) -> Void = { _ in }
    var onRemove: (ClaudeAccount) -> Void = { _ in }
    var onAdd: () -> Void = {}
    private weak var button: QuietButton?
    private var isClosing = false
    private var closingEvent: TimeInterval?

    override var canBecomeKey: Bool { true }

    init(_ choices: [Choice]) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let box = NSBox(), stack = NSStackView()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        contentView = box
        rows = choices.map { choice in
            let row = AccountRow(choice)
            row.onChoose = { [weak self] in self?.answer { $0.onChoose(choice.account) } }
            if let account = choice.account {
                row.onRename = { [weak self] in self?.answer { $0.onRename(account) } }
                row.onRemove = { [weak self] in self?.answer { $0.onRemove(account) } }
            }
            return row
        }
        addButton.target = self
        addButton.action = #selector(addClicked(_:))
        stack.orientation = .vertical
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in rows + [addButton] as [NSView] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalToConstant: Self.width - 2 * Self.padding).isActive = true
        }
        if let last = rows.last { stack.setCustomSpacing(Self.padding, after: last) }
        let content = box.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        setContentSize(NSSize(width: Self.width, height: box.fittingSize.height))
    }

    func show(login: String, ofRow index: Int) { rows[index].choice.login = login }

    /// Right below the button, and as far to the right.
    func open(below button: QuietButton, of parent: NSWindow) {
        self.button = button
        let anchor = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? parent.frame
        appearance = parent.appearance
        let left = (parent.screen ?? NSScreen.main)?.visibleFrame.minX ?? 0
        setFrameOrigin(NSPoint(x: max(left, anchor.maxX - frame.width), y: anchor.minY - 4 - frame.height))
        button.isOpen = true
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
    }

    private func answer(_ work: (AccountPanel) -> Void) {
        close()
        work(self)
    }

    @objc private func addClicked(_ sender: Any?) { answer { $0.onAdd() } }

    // MARK: The keyboard

    private enum Key { static let enter = 36, keypadEnter = 76, escape = 53, down = 125, up = 126 }

    override func keyDown(with event: NSEvent) {
        let marked = rows.firstIndex(where: \.isMarked)
        switch Int(event.keyCode) {
        case Key.escape: close()
        case Key.down: mark(min((marked ?? -1) + 1, rows.count - 1))
        case Key.up: mark(max((marked ?? rows.count) - 1, 0))
        case Key.enter, Key.keypadEnter: if let marked { rows[marked].onChoose() }
        default: super.keyDown(with: event)
        }
    }

    private func mark(_ index: Int) { for (place, row) in rows.enumerated() { row.isMarked = place == index } }

    // MARK: Closing

    override func resignKey() {
        super.resignKey()
        close(returningKey: false)
    }

    override func close() { close(returningKey: true) }
    override func performClose(_ sender: Any?) { close() }

    private func close(returningKey: Bool) {
        guard !isClosing, let parent else { return }
        isClosing = true
        closingEvent = NSApp.currentEvent?.timestamp
        parent.removeChildWindow(self)
        super.close()
        if returningKey { parent.makeKey() }
        button?.isOpen = false
        isClosing = false
    }

    /// Whether the click that is being handled has just closed it: that one must not open it again.
    var wasClosedByCurrentEvent: Bool { closingEvent != nil && closingEvent == NSApp.currentEvent?.timestamp }
}

/// The letters of an account, its name, and who is logged in.
final class AccountRow: QuietButton {
    var choice: AccountPanel.Choice { didSet { describe() } }
    var isMarked = false { didSet { needsDisplay = true } }
    var onChoose: () -> Void = {}
    var onRename: (() -> Void)? { didSet { renameButton.isHidden = onRename == nil } }
    var onRemove: (() -> Void)? { didSet { removeButton.isHidden = onRemove == nil } }
    let renameButton: NSButton = IconButton("pencil", "Rename", size: 24, pointSize: 13), removeButton: NSButton = IconButton("trash", "Remove", size: 24, pointSize: 12)
    override var activity: NSTrackingArea.Options { .activeAlways }

    init(_ choice: AccountPanel.Choice) {
        self.choice = choice
        super.init(frame: .zero)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        target = self
        action = #selector(chosen(_:))
        for (button, action) in [(renameButton, #selector(rename(_:))), (removeButton, #selector(remove(_:)))] {
            button.target = self
            button.action = action
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            button.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            renameButton.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -2),
        ])
        describe()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func describe() {
        toolTip = choice.login.isEmpty ? nil : choice.login
        setAccessibilityLabel([choice.name, choice.login].filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityValue(choice.isCurrent)
        needsDisplay = true
    }

    @objc private func chosen(_ sender: Any?) { onChoose() }
    @objc private func rename(_ sender: Any?) { onRename?() }
    @objc private func remove(_ sender: Any?) { onRemove?() }

    override func draw(_ dirtyRect: NSRect) {
        if choice.isCurrent {
            Theme.rowSelection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        } else if isMarked {
            Theme.inactiveSelection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        } else {
            drawBackground()
        }
        let badge = ProjectBadge.image(choice.name), size = badge.size
        badge.draw(in: NSRect(x: 8, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let x = 8 + size.width + 8, room = (onRename == nil ? bounds.maxX - 8 : renameButton.frame.minX - 4) - x
        func draw(_ text: String, _ font: NSFont, _ color: NSColor, y: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            (text as NSString).draw(in: NSRect(x: x, y: y, width: room, height: 18), withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        draw(choice.name, .systemFont(ofSize: 13, weight: .medium), .labelColor, y: choice.login.isEmpty ? 12 : 4)
        draw(choice.login, .systemFont(ofSize: 12), .secondaryLabelColor, y: 20)
    }
}

/// The one button below a list, with an edge.
final class AddButton: QuietButton {
    override var activity: NSTrackingArea.Options { .activeAlways }

    init(_ title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        refusesFirstResponder = true
        setAccessibilityLabel(title)
        heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        Theme.separator.setStroke()
        edge.stroke()
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor]), size = text.size()
        let plus = Self.symbol("plus", 12, .labelColor), mark = plus?.size ?? .zero, x = (bounds.width - size.width - mark.width - 6) / 2
        plus?.draw(in: NSRect(x: x, y: (bounds.height - mark.height) / 2, width: mark.width, height: mark.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        text.draw(at: NSPoint(x: x + mark.width + 6, y: (bounds.height - size.height) / 2))
    }
}
