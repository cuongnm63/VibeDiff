import AppKit
import VibeDiffCore

/// Above the message: the file on screen, and the files and code that go along with it, each with a button to leave it out.
final class ContextChips: NSView {
    private static let gap: CGFloat = 6
    var onRemove: (ChatContext) -> Void = { _ in }
    private(set) var shown: [ChatContext] = []
    private var chips: [ContextChip] = []
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)

    init() {
        super.init(frame: .zero)
        height.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ contexts: [ChatContext]) {
        guard contexts != shown else { return }
        shown = contexts
        chips.forEach { $0.removeFromSuperview() }
        let names = Dictionary(grouping: Set(contexts.map(\.path))) { ($0 as NSString).lastPathComponent }
        chips = contexts.map { context in
            let path = context.title as NSString, folder = path.deletingLastPathComponent as NSString
            // Files of the same name say where they are.
            let isOne = names[(context.path as NSString).lastPathComponent, default: []].count < 2 || folder.length == 0
            return ContextChip(context, name: isOne ? path.lastPathComponent : "\(folder.lastPathComponent)/\(path.lastPathComponent)") { [weak self] in self?.onRemove(context) }
        }
        chips.forEach(addSubview)
        isHidden = contexts.isEmpty
        place()
    }

    override func setFrameSize(_ size: NSSize) {
        let isNew = size.width != frame.width
        super.setFrameSize(size)
        if isNew { place() }
    }

    /// In as many rows as they need.
    private func place() {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for chip in chips {
            var size = chip.fittingSize
            if bounds.width > 0 { size.width = min(size.width, bounds.width) }
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += row + Self.gap
            }
            chip.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            x += size.width + Self.gap
            row = size.height
        }
        height.constant = y + row
    }
}

private final class ContextChip: NSView {
    private let onRemove: () -> Void

    init(_ context: ChatContext, name: String, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        wantsLayer = true
        let (symbol, meaning) = switch context {
        case .openFile: ("doc.text", "Claude is told that you have this file open.")
        case .file: ("paperclip", "Claude is told that your message refers to this file.")
        case .selection: ("text.quote", "This code goes along with your message.")
        }
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        icon.contentTintColor = ChatTheme.secondaryText
        let label = NSTextField(labelWithString: name)
        label.font = ChatTheme.small
        label.textColor = ChatTheme.text
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remove = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Leave out \(context.title)")!, target: self, action: #selector(removeClicked(_:)))
        remove.isBordered = false
        remove.refusesFirstResponder = true
        remove.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
        remove.contentTintColor = ChatTheme.secondaryText
        toolTip = "\(context.title)\n\(meaning)"
        let stack = NSStackView(views: [icon, label, remove])
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 5
        layer?.backgroundColor = ChatTheme.codeBackground.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = ChatTheme.inputBorder.cgColor
    }

    @objc private func removeClicked(_ sender: Any?) { onRemove() }
}
