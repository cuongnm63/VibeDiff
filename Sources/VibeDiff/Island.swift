import AppKit

/// The look of WebStorm's Islands: rounded panes on a frame, which has the project's color at its top left corner.
enum Island {
    static let gap: CGFloat = 6
    static let radius: CGFloat = 10
}

extension NSView {
    /// Rounded, with a background of its own.
    func becomeIsland() {
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = Island.radius
        let background = IslandBackground()
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor), background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor), background.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    /// Of an island: a blue edge while the keyboard is in it.
    var showsFocusRing: Bool {
        get { subviews.contains { $0 is IslandRing } }
        set {
            guard newValue != showsFocusRing else { return }
            guard newValue else { return subviews.filter { $0 is IslandRing }.forEach { $0.removeFromSuperview() } }
            let ring = IslandRing()
            ring.translatesAutoresizingMaskIntoConstraints = false
            addSubview(ring)
            NSLayoutConstraint.activate([
                ring.topAnchor.constraint(equalTo: topAnchor), ring.bottomAnchor.constraint(equalTo: bottomAnchor),
                ring.leadingAnchor.constraint(equalTo: leadingAnchor), ring.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
    }
}

private final class IslandRing: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.borderColor = Theme.focusRing.cgColor
        layer?.borderWidth = 1.5
        layer?.cornerRadius = Island.radius
        // Above what is added to the island later.
        layer?.zPosition = 1000
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One color, which a layer shows without a bitmap.
private final class IslandBackground: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.background.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Its dividers are the gaps between the islands.
final class IslandSplitView: NSSplitView {
    override var dividerThickness: CGFloat { Island.gap }
    override func drawDivider(in rect: NSRect) {}
}

/// Behind everything in the window, also below the toolbar.
final class FrameView: NSView {
    /// Where the color is strongest, below the project's name, and how far it reaches.
    private static let center: CGFloat = 115, reach = NSSize(width: 600, height: 280)
    private let color: NSColor
    private let glow = CAGradientLayer(), edge = CAGradientLayer()

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        glow.type = .radial
        glow.startPoint = CGPoint(x: Self.center / (Self.center + Self.reach.width), y: 0)
        glow.endPoint = CGPoint(x: 1, y: 1)
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, frame = Theme.frame.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = frame
        for gradient in [glow, edge] where gradient.superlayer !== layer { layer.addSublayer(gradient) }
        glow.frame = NSRect(x: 0, y: 0, width: Self.center + Self.reach.width, height: Self.reach.height)
        edge.frame = NSRect(x: 0, y: 0, width: Self.center, height: Self.reach.height)
        glow.colors = [color.withAlphaComponent(isDark ? 0.4 : 0.3).cgColor, color.withAlphaComponent(0).cgColor]
        edge.colors = [frame, frame.copy(alpha: 0) ?? frame]
        CATransaction.commit()
    }
}

/// A selected row, rounded, whose text keeps its colors.
final class IslandRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? Theme.rowSelection : Theme.inactiveSelection).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 6, yRadius: 6).fill()
    }
}
