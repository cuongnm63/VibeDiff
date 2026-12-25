import AppKit

/// A list that drops down from a button of the header, with actions above it and one below. It takes the keyboard while it is open; the window keeps its own focus for afterwards.
final class DropdownPanel: NSPanel {
    /// It grows with long names, and stays so wide while the list is filtered.
    private var width: CGFloat
    private static let widest: CGFloat = 760
    private static let visibleRows = 12
    private static let actionHeight: CGFloat = 28

    let list: FilterListView
    let actions: [MenuAction]
    private let footer: NSButton?
    private var top = NSPoint.zero
    private let onFooter: () -> Void
    private(set) weak var button: NSView?
    private var isClosing = false
    var onClose: () -> Void = {}
    private var closingEvent: TimeInterval?

    override var canBecomeKey: Bool { true }

    init(list: FilterListView, width: CGFloat = 420, actions: [MenuAction] = [], footer title: String? = nil, onFooter: @escaping () -> Void = {}) {
        self.list = list
        self.width = width
        self.actions = actions
        footer = title.map { ActionRow($0, inset: 28) }
        self.onFooter = onFooter
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        build()
        list.onCancel = { [weak self] in self?.close() }
        list.onResize = { [weak self] in self?.fit() }
        guard list.onMenu != nil else { return }
        list.onHover = { [weak self] in self?.pointer(on: $0) }
        list.onClickMenu = { [weak self] in self?.showActions(ofRow: $0) }
    }

    // MARK: What can be done with a row

    private(set) var side: ActionPanel?
    private var sideRow = -1, sideID: String?
    private var sideTask: Task<Void, Never>?
    /// On the way to what is open, the pointer may cross other rows.
    private static let delay: Duration = .milliseconds(150), leave: Duration = .milliseconds(350)

    private func pointer(on row: Int) {
        sideTask?.cancel()
        guard row != sideRow || side == nil else { return }
        let hasMenu = row >= 0 && list.menu(ofRow: row) != nil
        guard hasMenu || side != nil else { return }
        sideTask = Task { [weak self] in
            try? await Task.sleep(for: hasMenu ? Self.delay : Self.leave)
            guard !Task.isCancelled, let self else { return }
            if hasMenu { showActions(ofRow: row) } else { closeActions() }
        }
    }

    func showActions(ofRow row: Int) {
        sideTask?.cancel()
        guard isVisible, let menu = list.menu(ofRow: row) else { return }
        closeActions()
        let own = list.side(ofRow: row), shown = ActionPanel(own?.actions ?? menu, list: own?.list)
        shown.onPointer = { [weak self] isInside in
            self?.sideTask?.cancel()
            if !isInside { self?.pointer(on: -1) }
        }
        (side, sideRow, sideID) = (shown, row, list.shown[row].id)
        list.keepsMark = true
        shown.open(beside: place(ofRow: row), of: self)
    }

    private func place(ofRow row: Int) -> NSRect { convertToScreen(list.table.convert(list.table.rect(ofRow: row), to: nil)) }

    /// Numbers of new commits come while someone looks at it, so it stays with its row.
    private func keepActions() {
        guard let side else { return }
        guard list.typed.isEmpty, let row = list.shown.firstIndex(where: { $0.id == sideID }) else { return closeActions() }
        contentView?.layoutSubtreeIfNeeded()
        sideRow = row
        side.place(beside: place(ofRow: row))
    }

    private func closeActions() {
        guard let side else { return }
        removeChildWindow(side)
        side.close()
        (self.side, sideRow, sideID) = (nil, -1, nil)
        list.keepsMark = false
    }

    private func build() {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        contentView = box
        let content = box.contentView!
        list.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(list)
        var top = content.topAnchor
        if !actions.isEmpty {
            let buttons = actions.enumerated().map { index, item in
                let button = ActionRow(item.title, inset: 28)
                button.tag = index
                style(button, #selector(actionClicked(_:)))
                return button
            }
            let line = separator()
            for view in buttons + [line] as [NSView] { content.addSubview(view) }
            for button in buttons {
                NSLayoutConstraint.activate([
                    button.topAnchor.constraint(equalTo: top, constant: button.tag == 0 ? 4 : 0),
                    button.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
                    button.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
                    button.heightAnchor.constraint(equalToConstant: Self.actionHeight),
                ])
                top = button.bottomAnchor
            }
            NSLayoutConstraint.activate([
                line.topAnchor.constraint(equalTo: top, constant: 4),
                line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                line.heightAnchor.constraint(equalToConstant: 1),
            ])
            top = line.bottomAnchor
        }
        var bottom = content.bottomAnchor
        if let footer {
            let line = separator()
            style(footer, #selector(footerClicked(_:)))
            for view in [line, footer] as [NSView] { content.addSubview(view) }
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                line.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -3),
                footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
                footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
                footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -3),
                footer.heightAnchor.constraint(equalToConstant: 26),
            ])
            bottom = line.topAnchor
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: top),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottom),
        ])
    }

    private func separator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    private func style(_ button: NSButton, _ action: Selector) {
        button.target = self
        button.action = action
        button.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    /// `anchor` is the button; `parent` the project window, which is not the button's window in full screen.
    func open(below anchor: NSView, of parent: NSWindow) {
        let frame = anchor.window?.convertToScreen(anchor.convert(anchor.bounds, to: nil)) ?? parent.frame
        button = anchor
        top = NSPoint(x: frame.minX, y: frame.minY - 4)
        appearance = parent.appearance
        fit()
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(list)
    }

    private func fit() {
        if !list.holdsCode { width = min(max(width, list.neededWidth), Self.widest) }
        var height = list.fittingHeight(rows: Self.visibleRows) + (footer == nil ? 0 : 33)
            + (actions.isEmpty ? 0 : CGFloat(actions.count) * Self.actionHeight + 9)
        var x = top.x
        if let visible = (parent?.screen ?? NSScreen.main)?.visibleFrame {
            x = max(visible.minX, min(x, visible.maxX - width))
            height = min(height, max(120, top.y - visible.minY - 8))
        }
        setFrame(NSRect(x: x, y: top.y - height, width: width, height: height), display: true)
        keepActions()
    }

    @objc private func actionClicked(_ sender: NSButton) {
        close()
        actions[sender.tag].choose(nil)
    }

    @objc private func footerClicked(_ sender: Any?) {
        close()
        onFooter()
    }

    /// A click outside, or another app: the keyboard is already where the user wants it.
    override func resignKey() {
        super.resignKey()
        close(returningKey: false)
    }

    override func close() { close(returningKey: true) }

    private func close(returningKey: Bool) {
        guard !isClosing, parent != nil else { return }
        isClosing = true
        sideTask?.cancel()
        closeActions()
        closingEvent = NSApp.currentEvent?.timestamp
        let parent = parent
        parent?.removeChildWindow(self)
        super.close()
        if returningKey { parent?.makeKey() }
        onClose()
        isClosing = false
    }

    /// Whether the event being handled is the one that closed the panel: a click on its own button, which must not open it again.
    var wasClosedByCurrentEvent: Bool { closingEvent != nil && closingEvent == NSApp.currentEvent?.timestamp }
}
