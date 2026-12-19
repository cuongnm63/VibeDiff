import AppKit

/// A box over the window with a field that takes the keyboard, and gives it back when the box closes.
class FloatingPanel: NSView {
    let field: QueryField
    let content = NSView()
    private var focus: FocusMemory?
    private var focusWatch: NSKeyValueObservation?
    var isOpen: Bool { superview != nil }

    init(placeholder: String) {
        field = QueryField(placeholder: placeholder)
        super.init(frame: .zero)
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        box.contentView = content
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow?.shadowBlurRadius = 18
        shadow?.shadowOffset = NSSize(width: 0, height: -6)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A list whose rows are chosen while the field keeps the keyboard, so typing goes on after a click.
    static func style(_ table: NSTableView, label: String) -> NSScrollView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.refusesFirstResponder = true
        table.setAccessibilityLabel(label)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    // What is under the panel would show its cursor here.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}

    /// Where the panel goes in `host`.
    func placement(in host: NSView) -> [NSLayoutConstraint] { [] }
    func didOpen() {}
    func didClose() {}

    /// Shows the panel over `host` with the last text selected.
    func open(over host: NSView) {
        if !isOpen {
            focus = FocusMemory(host.window)
            translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(self)
            NSLayoutConstraint.activate(placement(in: host))
            host.layoutSubtreeIfNeeded()
            didOpen()
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        // A click or a shortcut that takes the keyboard to another pane means the user is done here.
        focusWatch = window?.observe(\.firstResponder) { [weak self] _, _ in
            // The responder passes through the window itself while the field is being set up.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.closeIfFocusLeft() } }
        }
    }

    func close(restoringFocus: Bool) {
        guard isOpen else { return }
        focusWatch = nil
        let window = window
        let hadFocus = hasFocus
        if restoringFocus, let host = superview { focus?.restore(or: host) }
        removeFromSuperview()
        if !restoringFocus, hadFocus { window?.makeFirstResponder(nil) }
        focus = nil
        didClose()
    }

    private var hasFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }

    private func closeIfFocusLeft() {
        if isOpen, !hasFocus { close(restoringFocus: false) }
    }
}
