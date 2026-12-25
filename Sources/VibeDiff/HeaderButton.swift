import AppKit
import VibeDiffCore

/// Draws a quiet background while the pointer is over it or it is pressed, as the buttons of WebStorm's header.
class QuietButton: NSButton {
    private(set) var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    /// Its dropdown is open.
    var isOpen = false { didSet { if isOpen != oldValue { needsDisplay = true } } }

    /// When the pointer counts.
    var activity: NSTrackingArea.Options { .activeInActiveApp }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseEnteredAndExited, activity])
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        super.draw(dirtyRect)
    }

    func drawBackground() {
        guard isEnabled, isHovered || isHighlighted || isOpen else { return }
        NSColor.labelColor.withAlphaComponent(isHighlighted || isOpen ? 0.16 : 0.09).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
    }
}

/// A symbol without a border, such as the cross of a tab.
final class IconButton: QuietButton {
    init(_ symbol: String, _ title: String, size: CGFloat = 22, pointSize: CGFloat = 12, weight: NSFont.Weight = .regular) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        symbolConfiguration = .init(pointSize: pointSize, weight: weight)
        imagePosition = .imageOnly
        isBordered = false
        refusesFirstResponder = true
        contentTintColor = .secondaryLabelColor
        toolTip = title
        setAccessibilityLabel(title)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One symbol, in a color that says what it does.
final class ActionButton: QuietButton {
    static let size: CGFloat = 26
    private(set) var symbol = ""
    private var color = NSColor.labelColor

    init(_ symbol: String = "", _ title: String = "", target: AnyObject? = nil, action: Selector? = nil) {
        super.init(frame: .zero)
        isBordered = false
        title.isEmpty ? () : show(symbol, title)
        self.title = ""
        self.target = target
        self.action = action
        refusesFirstResponder = true
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Self.size), heightAnchor.constraint(equalToConstant: Self.size)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `shortcut` stands behind the title in the tooltip.
    func show(_ symbol: String, _ title: String, shortcut: String = "", color: NSColor = .secondaryLabelColor) {
        self.symbol = symbol
        self.color = color
        toolTip = shortcut.isEmpty ? title : "\(title) (\(shortcut))"
        setAccessibilityLabel(title)
        needsDisplay = true
    }

    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        guard let image = Self.symbol(symbol, 13, isEnabled ? color : .quaternaryLabelColor) else { return }
        let size = image.size
        image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// A button that opens something, mostly a dropdown: an icon, a name, and an arrow.
final class HeaderButton: QuietButton {
    enum Icon: Equatable { case none, symbol(String), file(String), letters }

    private static let height: CGFloat = 28
    /// A longer name is cut in the middle.
    var widestName: CGFloat = 150 {
        didSet { if widestName != oldValue { showTitle() } }
    }
    private let textFont: NSFont
    private let icon: Icon
    private let inset: CGFloat
    private let hasArrow: Bool
    private(set) var name = ""
    private(set) var badge = 0
    /// An arrow behind the name: there is something to pull.
    var hasNews = false {
        didSet {
            guard hasNews != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    /// Right click, or Control and a click.
    var onSecondaryClick: (() -> Void)?

    init(icon: Icon = .none, label: String, fontSize: CGFloat = 14, weight: NSFont.Weight = .regular, inset: CGFloat = 8, widest: CGFloat? = 240, hasArrow: Bool = true) {
        self.hasArrow = hasArrow
        self.icon = icon
        self.inset = inset
        textFont = .systemFont(ofSize: fontSize, weight: weight)
        super.init(frame: .zero)
        isBordered = false
        refusesFirstResponder = true
        // On mouse down, like a menu; this also lets a click on the button of an open dropdown only close it.
        sendAction(on: .leftMouseDown)
        setAccessibilityLabel(label)
        if let widest { widthAnchor.constraint(lessThanOrEqualToConstant: widest).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The toolbar has a context menu of its own, which a plain `menu` would compete with.
    override func rightMouseDown(with event: NSEvent) {
        if let onSecondaryClick { onSecondaryClick() } else { super.rightMouseDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let onSecondaryClick { onSecondaryClick() } else { super.mouseDown(with: event) }
    }

    /// `badge`: how many of them run; none at 0.
    func show(_ name: String, badge: Int = 0) {
        guard name != self.name || badge != self.badge else { return }
        self.name = name
        self.badge = badge
        showTitle()
        setAccessibilityValue(badge > 0 ? "\(name), \(badge) running" : name)
    }

    private func showTitle() {
        title = shortened(name)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The button itself would cut the end.
    private func shortened(_ name: String) -> String {
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: textFont]).width <= widestName }
        if fits(name) { return name }
        var kept = min(name.count, 60)
        while kept > 2, !fits(name.prefix((kept + 1) / 2) + "\u{2026}" + name.suffix(kept / 2)) { kept -= 1 }
        return name.prefix((kept + 1) / 2) + "\u{2026}" + name.suffix(kept / 2)
    }

    // MARK: Drawing

    private static let gap: CGFloat = 6
    private static let arrowWidth: CGFloat = 10
    private var newsImage: NSImage? { Self.symbol("arrow.down", 12, Theme.news, weight: .bold) }

    private func image(_ color: NSColor) -> NSImage? {
        switch icon {
        case .none: nil
        case .symbol(let name): Self.symbol(name, textFont.pointSize, color)
        case .file(let path): FileIcons.image(of: path)
        case .letters: ProjectBadge.image(name)
        }
    }

    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize {
        let text = (title as NSString).size(withAttributes: [.font: textFont]).width
        let parts = [image(.labelColor)?.size.width, badge > 0 ? CountBadge.image(badge).size.width : nil, hasNews ? newsImage?.size.width : nil].compactMap { $0.map { $0 + Self.gap } }
        return NSSize(width: ceil(2 * inset + parts.reduce(0, +) + text + (hasArrow ? Self.gap + Self.arrowWidth : 0)), height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        let color: NSColor = isEnabled ? .labelColor : .tertiaryLabelColor
        var x = inset
        func draw(_ image: NSImage?, then gap: CGFloat) {
            guard let image else { return }
            let size = image.size
            image.draw(in: NSRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
            x += size.width + gap
        }
        draw(image(color), then: Self.gap)
        if badge > 0 { draw(CountBadge.image(badge), then: Self.gap) }
        let text = NSAttributedString(string: title, attributes: [.font: textFont, .foregroundColor: color]), size = text.size()
        text.draw(at: NSPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
        x += size.width + Self.gap
        if hasNews { draw(newsImage, then: Self.gap) }
        guard hasArrow else { return }
        draw(Self.symbol("chevron.down", 9, isEnabled ? .secondaryLabelColor : .tertiaryLabelColor, weight: .semibold), then: 0)
    }
}

/// The first letters of a project or an account on a color of its own, which stays the same.
enum ProjectBadge {
    private static let colors: [(UInt32, UInt32)] = [
        (0x3574F0, 0x1F5AD1), (0x8A5CF5, 0x6B3FD4), (0x1F9D6B, 0x13784F), (0xE0752D, 0xBF5914), (0xD6487E, 0xB02F62), (0x168FA8, 0x0B6F85), (0xC79A1B, 0xA27B0C), (0xDB5C5C, 0xB84040),
    ]
    private static let size: CGFloat = 18

    static func letters(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        return words.prefix(2).compactMap(\.first).map { $0.uppercased() }.joined()
    }

    /// Not `hashValue`, which is another one at every launch.
    static func color(_ name: String) -> Int { Int(name.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } % UInt32(colors.count)) }

    private static func color(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func nsColor(_ name: String) -> NSColor { color(colors[color(name)].0) }

    static func image(_ name: String) -> NSImage {
        let (top, bottom) = colors[Self.color(name)], letters = letters(name)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSGradient(starting: color(top), ending: color(bottom))?.draw(in: NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5), angle: -90)
            let text = NSAttributedString(string: letters, attributes: [.font: NSFont.systemFont(ofSize: letters.count > 1 ? 9 : 11, weight: .bold), .foregroundColor: NSColor.white]), inner = text.size()
            text.draw(at: NSPoint(x: (rect.width - inner.width) / 2, y: (rect.height - inner.height) / 2))
            return true
        }
    }
}
