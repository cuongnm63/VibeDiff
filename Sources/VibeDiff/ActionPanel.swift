import AppKit

/// What can be done with the row below the pointer, next to the list it is in. It never takes the keyboard, so the list stays open.
final class ActionPanel: NSPanel {
    private static let rowHeight: CGFloat = 28
    private(set) var buttons: [NSButton] = []
    private let actions: [MenuAction]
    let list: FilterListView?
    private let stack = NSStackView()
    private var row = NSRect.zero
    private static let visibleRows = 12, widest: CGFloat = 480
    /// The pointer came or left.
    var onPointer: (Bool) -> Void = { _ in }

    override var canBecomeKey: Bool { false }

    init(_ menu: NSMenu, list: FilterListView? = nil) {
        let items = menu.items
        self.list = list
        actions = items.compactMap { $0.representedObject as? MenuAction }
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let box = NSBox(), content = PointerView()
        content.onPointer = { [weak self] in self?.onPointer($0) }
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        box.contentView = content
        contentView = box
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        for item in items {
            if item.isSeparatorItem {
                let line = NSBox()
                line.boxType = .separator
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                continue
            }
            let button = ActionRow(item.title)
            button.tag = buttons.count
            button.isEnabled = item.isEnabled
            button.target = self
            button.action = #selector(clicked(_:))
            buttons.append(button)
            stack.addArrangedSubview(button)
            button.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
            button.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
        ])
        guard let list else {
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4).isActive = true
            setContentSize(box.fittingSize)
            return
        }
        let line = NSBox()
        line.boxType = .separator
        for view in [line, list] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: content.leadingAnchor), view.trailingAnchor.constraint(equalTo: content.trailingAnchor)])
        }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4), line.heightAnchor.constraint(equalToConstant: 1),
            list.topAnchor.constraint(equalTo: line.bottomAnchor), list.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        list.onResize = { [weak self] in self?.fit() }
    }

    /// It grows with long names, and stays so wide while folders open and close.
    private func fit() {
        guard let list, let parent else { return }
        let area = parent.screen?.visibleFrame ?? parent.frame
        let width = max(frame.width, 260, stack.fittingSize.width + 8, min(list.neededWidth, Self.widest))
        setContentSize(NSSize(width: width, height: min(stack.fittingSize.height + 9 + list.fittingHeight(rows: Self.visibleRows), area.height)))
        place(beside: row)
    }

    @objc private func clicked(_ sender: NSButton) { if actions.indices.contains(sender.tag) { actions[sender.tag].choose(nil) } }

    /// `row`: on the screen.
    func open(beside row: NSRect, of parent: NSWindow) {
        self.row = row
        appearance = parent.appearance
        parent.addChildWindow(self, ordered: .above)
        if list == nil { place(beside: row) } else { fit() }
    }

    func place(beside row: NSRect) {
        self.row = row
        guard let parent else { return }
        let area = parent.screen?.visibleFrame ?? parent.frame
        let right = parent.frame.maxX + 2, left = parent.frame.minX - frame.width - 2
        setFrameOrigin(NSPoint(x: right + frame.width <= area.maxX ? right : max(area.minX, left), y: max(area.minY, min(row.maxY + 4, area.maxY) - frame.height)))
    }
}

private final class PointerView: NSView {
    var onPointer: (Bool) -> Void = { _ in }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseEnteredAndExited, .activeAlways])
    }

    override func mouseEntered(with event: NSEvent) { onPointer(true) }
    override func mouseExited(with event: NSEvent) { onPointer(false) }
}

/// A line of text that is a button, as in a menu.
final class ActionRow: QuietButton {
    private let inset: CGFloat
    override var activity: NSTrackingArea.Options { .activeAlways }

    init(_ title: String, inset: CGFloat = 12) {
        self.inset = inset
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        refusesFirstResponder = true
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var text: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: isEnabled ? NSColor.labelColor : .tertiaryLabelColor])
    }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(text.size().width) + 2 * inset, height: 26) }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        let text = text, height = text.size().height
        text.draw(with: NSRect(x: inset, y: (bounds.height - height) / 2, width: max(0, bounds.width - inset - 8), height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
