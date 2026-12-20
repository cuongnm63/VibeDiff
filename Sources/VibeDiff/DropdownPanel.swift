import AppKit

/// A list that drops down from a button of the header, with actions above it and one below. It takes the keyboard while it is open; the window keeps its own focus for afterwards.
final class DropdownPanel: NSPanel {
    private let width: CGFloat
    private static let visibleRows = 12
    private static let actionHeight: CGFloat = 26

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
        footer = title.map { NSButton(title: $0, target: nil, action: nil) }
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
                let button = NSButton(title: item.title, target: nil, action: nil)
                button.tag = index
                style(button, #selector(actionClicked(_:)))
                return button
            }
            let line = separator()
            for view in buttons + [line] as [NSView] { content.addSubview(view) }
            for button in buttons {
                NSLayoutConstraint.activate([
                    button.topAnchor.constraint(equalTo: top, constant: button.tag == 0 ? 4 : 0),
                    button.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 32),
                    button.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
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
                line.bottomAnchor.constraint(equalTo: footer.topAnchor),
                footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 32),
                footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
                footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                footer.heightAnchor.constraint(equalToConstant: 32),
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
        button.isBordered = false
        button.alignment = .left
        button.lineBreakMode = .byTruncatingMiddle
        button.target = self
        button.action = action
        button.refusesFirstResponder = true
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
        var height = list.fittingHeight(rows: Self.visibleRows) + (footer == nil ? 0 : 33)
            + (actions.isEmpty ? 0 : CGFloat(actions.count) * Self.actionHeight + 9)
        var x = top.x
        if let visible = (parent?.screen ?? NSScreen.main)?.visibleFrame {
            x = max(visible.minX, min(x, visible.maxX - width))
            height = min(height, max(120, top.y - visible.minY - 8))
        }
        setFrame(NSRect(x: x, y: top.y - height, width: width, height: height), display: true)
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
