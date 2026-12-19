import AppKit

/// A list that drops down from a button of the header. It takes the keyboard while it is open; the window keeps its own focus for afterwards.
final class DropdownPanel: NSPanel {
    static let width: CGFloat = 420
    private static let visibleRows = 12

    let list: FilterListView
    private let footer: NSButton?
    private var top = NSPoint.zero
    private let onFooter: () -> Void
    private(set) weak var button: NSView?
    private var isClosing = false
    private var closingEvent: TimeInterval?

    override var canBecomeKey: Bool { true }

    init(list: FilterListView, footer title: String? = nil, onFooter: @escaping () -> Void = {}) {
        self.list = list
        footer = title.map { NSButton(title: $0, target: nil, action: nil) }
        self.onFooter = onFooter
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100), styleMask: [.borderless, .nonactivatingPanel],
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
        var bottom = content.bottomAnchor
        if let footer {
            let line = NSBox()
            line.boxType = .separator
            footer.isBordered = false
            footer.alignment = .left
            footer.target = self
            footer.action = #selector(footerClicked(_:))
            footer.refusesFirstResponder = true
            for view in [line, footer] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(view)
            }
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
            list.topAnchor.constraint(equalTo: content.topAnchor),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottom),
        ])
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
        var x = top.x
        if let visible = (parent?.screen ?? NSScreen.main)?.visibleFrame {
            x = max(visible.minX, min(x, visible.maxX - Self.width))
            height = min(height, max(120, top.y - visible.minY - 8))
        }
        setFrame(NSRect(x: x, y: top.y - height, width: Self.width, height: height), display: true)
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
        isClosing = false
    }

    /// Whether the event being handled is the one that closed the panel: a click on its own button, which must not open it again.
    var wasClosedByCurrentEvent: Bool { closingEvent != nil && closingEvent == NSApp.currentEvent?.timestamp }
}
