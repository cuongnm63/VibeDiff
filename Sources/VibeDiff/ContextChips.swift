import AppKit
import VibeDiffCore

/// Above the message: the file on screen, and the files, code and pictures that go along with it, each with a button to leave it out.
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

    /// In as many rows as they need, each chip in the middle of its row.
    private func place() {
        var rows: [[(chip: ContextChip, size: NSSize)]] = [[]]
        var x: CGFloat = 0
        for chip in chips {
            var size = chip.fittingSize
            if bounds.width > 0 { size.width = min(size.width, bounds.width) }
            if x > 0, x + size.width > bounds.width {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append((chip, size))
            x += size.width + Self.gap
        }
        var y: CGFloat = 0
        for row in rows where !row.isEmpty {
            let tallest = row.map(\.size.height).max() ?? 0
            x = 0
            for (chip, size) in row {
                chip.frame = NSRect(x: x, y: y + ((tallest - size.height) / 2).rounded(), width: size.width, height: size.height)
                x += size.width + Self.gap
            }
            y += tallest + Self.gap
        }
        height.constant = max(0, y - Self.gap)
    }
}

private final class ContextChip: NSView {
    private let onRemove: () -> Void

    init(_ context: ChatContext, name: String, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        wantsLayer = true
        let meaning = switch context {
        case .openFile: "Claude is told that you have this file open."
        case .file: "Claude is told that your message refers to this file."
        case .selection: "This code goes along with your message."
        case .image: "This picture goes along with your message."
        }
        let icon = NSImageView(image: FileIcons.image(of: context.path))
        icon.imageScaling = .scaleProportionallyDown
        var iconSize = NSSize(width: 13, height: 13)
        if case .image(let image) = context, let thumbnail = image.thumbnail(longestSide: 96) {
            let height: CGFloat = 24
            iconSize = NSSize(width: min(48, max(12, (height * CGFloat(thumbnail.width) / CGFloat(thumbnail.height)).rounded())), height: height)
            icon.image = NSImage(cgImage: thumbnail, size: iconSize)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.wantsLayer = true
            icon.layer?.cornerRadius = 3
            icon.layer?.masksToBounds = true
        }
        icon.widthAnchor.constraint(equalToConstant: iconSize.width).isActive = true
        icon.heightAnchor.constraint(equalToConstant: iconSize.height).isActive = true
        let label = NSTextField(labelWithString: name)
        label.font = ChatTheme.small
        label.textColor = ChatTheme.text
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remove = IconButton("xmark", "Leave out \(context.title)", size: 15, pointSize: 8, weight: .semibold)
        remove.target = self
        remove.action = #selector(removeClicked(_:))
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
