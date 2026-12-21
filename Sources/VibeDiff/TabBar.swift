import AppKit

/// The tabs of the files, of the chats, and of the terminals and scripts, with a "+" after the last one.
final class TabBar: NSView {
    enum Status: Equatable { case none, idle, active, waiting, failed }

    struct Item: Equatable {
        var id: ObjectIdentifier
        var title: String
        var status = Status.none
        var toolTip = ""
        /// In italics: the next one takes its place.
        var isPassing = false
        /// Its title is never cut; the bar scrolls.
        var isWhole = false
        var mark: FileMark?
        var icon: NSImage?
    }

    static let height: CGFloat = 40

    private(set) var tabs: [TabView] = []
    let addButton: NSButton
    var onChoose: (ObjectIdentifier) -> Void = { _ in }
    var onClose: (ObjectIdentifier) -> Void = { _ in }
    /// The cross of a tab with Command: the other tabs go, that one stays.
    var onCloseOthers: (ObjectIdentifier) -> Void = { _ in }
    /// A double click.
    var onKeep: (ObjectIdentifier) -> Void = { _ in }
    var onAdd: () -> Void = {}
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    private var shown: ObjectIdentifier?
    private var laidOutWidth: CGFloat = 0

    private let isOfFiles: Bool

    /// `trailing` stays at the right end.
    init(addTitle: String, label: String, isOfFiles: Bool = false, trailing: NSView? = nil) {
        self.isOfFiles = isOfFiles
        addButton = IconButton("plus", addTitle)
        super.init(frame: .zero)
        addButton.target = self
        addButton.action = #selector(add(_:))
        stack.spacing = 2
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = stack
        for view in [scroll, addButton] + [trailing].compactMap({ $0 }) as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        // As wide as its tabs, so "+" follows the last one, but never so wide that "+" leaves the bar.
        let fits = scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        fits.priority = .defaultLow
        NSLayoutConstraint.activate([
            fits,
            heightAnchor.constraint(equalToConstant: Self.height),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            addButton.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 2),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.trailingAnchor.constraint(lessThanOrEqualTo: trailing?.leadingAnchor ?? trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
        ])
        if let trailing {
            NSLayoutConstraint.activate([
                trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ items: [Item], shown: ObjectIdentifier?) {
        if tabs.map(\.id) != items.map(\.id) {
            let known = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
            tabs.forEach { $0.removeFromSuperview() }
            tabs = items.map { item in
                if let tab = known[item.id] { return tab }
                let tab = TabView(id: item.id, isOfFiles: isOfFiles)
                tab.onChoose = { [weak self] in self?.onChoose(item.id) }
                tab.onClose = { [weak self] in self?.onClose(item.id) }
                tab.onCloseOthers = { [weak self] in self?.onCloseOthers(item.id) }
                tab.onKeep = { [weak self] in self?.onKeep(item.id) }
                return tab
            }
            for (index, tab) in tabs.enumerated() { stack.insertArrangedSubview(tab, at: index) }
        }
        for (tab, item) in zip(tabs, items) { tab.show(item, isShown: item.id == shown) }
        guard shown != self.shown else { return }
        self.shown = shown
        layoutSubtreeIfNeeded()
        revealShown()
    }

    private func revealShown() {
        if let tab = tabs.first(where: { $0.id == shown }) { tab.scrollToVisible(tab.bounds) }
    }

    override func layout() {
        super.layout()
        guard bounds.width != laidOutWidth else { return }
        laidOutWidth = bounds.width
        revealShown()
    }

    @objc private func add(_ sender: Any?) { onAdd() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        Theme.hairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

/// One tab: a dot for what it is doing, its name, and a button that closes it.
final class TabView: NSView {
    private static let widest: CGFloat = 200
    let id: ObjectIdentifier
    var onChoose: () -> Void = {}
    var onClose: () -> Void = {}
    var onCloseOthers: () -> Void = {}
    var onKeep: () -> Void = {}
    let dot = NSImageView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    let closeButton = IconButton("xmark", "Close", size: 18, pointSize: 10, weight: .medium)
    private lazy var widthLimit = widthAnchor.constraint(lessThanOrEqualToConstant: Self.widest)
    private var isShown = false
    private let isOfFiles: Bool
    private var isHovered = false { didSet { if isHovered != oldValue { showCross() } } }
    private(set) var item: TabBar.Item

    init(id: ObjectIdentifier, isOfFiles: Bool) {
        self.id = id
        self.isOfFiles = isOfFiles
        item = TabBar.Item(id: id, title: "")
        super.init(frame: .zero)
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.symbolConfiguration = .init(pointSize: 6, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        // A long title gives way, never the dot or the button.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyDown
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        for view in [dot, icon, closeButton] as [NSView] { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.toolTip = "Close\n\u{2318}-click closes the others"
        let stack = NSStackView(views: [dot, icon, label, closeButton])
        stack.spacing = 6
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthLimit,
            heightAnchor.constraint(equalToConstant: TabBar.height - 1),
        ])
        setAccessibilityRole(.radioButton)
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ item: TabBar.Item, isShown: Bool) {
        guard item != self.item || isShown != self.isShown else { return }
        self.item = item
        self.isShown = isShown
        if widthLimit.isActive == item.isWhole {
            widthLimit.isActive = !item.isWhole
            label.setContentCompressionResistancePriority(item.isWhole ? .required : .defaultLow, for: .horizontal)
        }
        label.stringValue = item.title
        let font = NSFont.systemFont(ofSize: 13)
        label.font = item.isPassing ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
        label.textColor = item.mark?.color ?? (isShown ? .labelColor : .secondaryLabelColor)
        dot.isHidden = item.status == .none
        icon.image = item.icon
        icon.isHidden = item.icon == nil
        let (color, meaning): (NSColor, String) = switch item.status {
        case .none, .idle: (.tertiaryLabelColor, "")
        case .active: (.systemGreen, "working")
        case .waiting: (.systemOrange, "waiting for you")
        case .failed: (.systemRed, "problem")
        }
        dot.contentTintColor = color
        toolTip = item.toolTip.isEmpty ? item.title : item.toolTip
        setAccessibilityLabel([item.title, meaning].filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityValue(isShown)
        showCross()
        needsDisplay = true
    }

    /// As in WebStorm: on the tab that is shown and below the pointer. Its room stays.
    private func showCross() { closeButton.alphaValue = isShown || isHovered ? 1 : 0 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseEnteredAndExited, .activeInActiveApp])
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard isShown else { return }
        let box = NSBezierPath(roundedRect: NSRect(x: 0.5, y: (bounds.height - 28) / 2 + 0.5, width: bounds.width - 1, height: 27), xRadius: 6, yRadius: 6)
        (isOfFiles ? Theme.fileTab : Theme.plainTab).setFill()
        box.fill()
        (isOfFiles ? Theme.fileTabEdge : Theme.plainTabEdge).setStroke()
        box.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        onChoose()
        if event.clickCount == 2 { onKeep() }
    }

    // The middle button closes, as in browsers.
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose() } }
    override func accessibilityPerformPress() -> Bool { onChoose(); return true }
    @objc private func close(_ sender: Any?) { if NSApp.currentEvent?.modifierFlags.contains(.command) == true { onCloseOthers() } else { onClose() } }
}

extension NSViewController {
    /// Shows `child` alone in `container`; the others of this controller that live there stay, hidden.
    func showOnly(_ child: NSViewController?, in container: NSView) {
        if let child, child.parent !== self {
            addChild(child)
            let view = child.view
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }
        child?.view.isHidden = false
        for other in children where other !== child && other.view.superview === container { other.view.isHidden = true }
    }

    func drop(_ child: NSViewController) {
        guard child.parent === self else { return }
        child.view.removeFromSuperview()
        child.removeFromParent()
    }
}
