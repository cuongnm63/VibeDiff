import AppKit

/// What the lists with a screen of their own have in common: a title with its buttons, a note, the rows, and in place of these a message with a button.
final class ListFrame: NSView {
    let table = TreeTable()
    private let scroll = NSScrollView()
    let titleLabel: NSTextField
    /// Beside the one that refreshes.
    let buttons = NSStackView()
    let refreshButton = IconButton("arrow.clockwise", "Refresh", size: 22, pointSize: 13)
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// Above the list, while an older one can still be shown.
    let noteLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)

    init(_ title: String) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.maximumNumberOfLines = 4
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.cell?.truncatesLastVisibleLine = true
        actionButton.bezelStyle = .push

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let message = NSStackView(views: [messageLabel, actionButton])
        message.orientation = .vertical
        message.spacing = 10
        buttons.spacing = 4
        buttons.addArrangedSubview(refreshButton)
        let top = NSStackView(views: [titleLabel, NSView(), buttons])
        let content = NSStackView(views: [top, noteLabel])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 4
        content.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 10)
        for view in [content, scroll, message] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            top.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -22),
            noteLabel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -22),
            scroll.topAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var note: String? {
        get { noteLabel.isHidden ? nil : noteLabel.stringValue }
        set {
            noteLabel.stringValue = newValue ?? ""
            noteLabel.isHidden = newValue == nil
        }
    }

    /// Scrolled as before after other rows came.
    func keepingPlace(_ change: () -> Void) {
        let origin = scroll.contentView.bounds.origin
        change()
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(NSRect(origin: origin, size: scroll.contentView.bounds.size)).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func redrawCells() { table.enumerateAvailableRowViews { view, _ in view.subviews.forEach { $0.needsDisplay = true } } }
}

/// A soft fill in place of the accent color, on which the states would not be readable.
final class ReviewRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.inactiveSelection.withAlphaComponent(isEmphasized ? 1 : 0.6).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Draws its two lines itself.
class ListCell: NSTableCellView {
    override var isFlipped: Bool { true }

    @discardableResult
    func draw(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, middle: CGFloat, width: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let size = line.size(), shown = min(ceil(size.width), max(0, width))
        line.draw(with: NSRect(x: x, y: middle - size.height / 2, width: shown, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return x + shown
    }

    func draw(_ image: NSImage?, center: NSPoint) {
        guard let image else { return }
        image.draw(in: NSRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// With its icon, it begins further to the right.
    func draw(group title: String, icon: NSImage? = nil, _ count: Int, _ isOpen: Bool) {
        let middle: CGFloat = 18
        draw(icon, center: NSPoint(x: 28, y: middle))
        var x = draw(title, .systemFont(ofSize: 13), .secondaryLabelColor, x: icon == nil ? 14 : 45, middle: middle)
        x = draw(String(count), .monospacedDigitSystemFont(ofSize: 13, weight: .regular), .tertiaryLabelColor, x: x + 6, middle: middle)
        draw(ReviewLook.symbol(isOpen ? "chevron.down" : "chevron.right", .tertiaryLabelColor, size: 8, weight: .semibold), center: NSPoint(x: x + 11, y: middle))
    }

    /// The first line, with how long ago it changed.
    func draw(title: String, age date: Date, x: CGFloat, right: CGFloat, middle: CGFloat) {
        let age = NSAttributedString(string: ReviewLook.age(date), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor])
        age.draw(at: NSPoint(x: right - age.size().width, y: middle - age.size().height / 2))
        draw(title, .systemFont(ofSize: 14, weight: .medium), .labelColor, x: x, middle: middle, width: right - age.size().width - 8 - x)
    }
}
