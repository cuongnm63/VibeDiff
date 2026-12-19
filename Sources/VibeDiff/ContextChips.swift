import AppKit
import VibeDiffCore

/// Above the message: the file on screen and the selections that go along with it, each with a button to leave it out.
final class ContextChips: NSStackView {
    var onRemove: (ChatContext) -> Void = { _ in }
    private(set) var shown: [ChatContext] = []

    init() {
        super.init(frame: .zero)
        spacing = 6
        setHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ contexts: [ChatContext]) {
        guard contexts != shown else { return }
        shown = contexts
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        for context in contexts { addArrangedSubview(ContextChip(context) { [weak self] in self?.onRemove(context) }) }
        isHidden = contexts.isEmpty
    }
}

private final class ContextChip: NSView {
    private let onRemove: () -> Void

    init(_ context: ChatContext, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        wantsLayer = true
        let isSelection = if case .selection = context { true } else { false }
        let icon = NSImageView(image: NSImage(systemSymbolName: isSelection ? "text.quote" : "doc.text", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        icon.contentTintColor = ChatTheme.secondaryText
        let label = NSTextField(labelWithString: (context.title as NSString).lastPathComponent)
        label.font = ChatTheme.small
        label.textColor = ChatTheme.text
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remove = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Leave out \(context.title)")!, target: self, action: #selector(removeClicked(_:)))
        remove.isBordered = false
        remove.refusesFirstResponder = true
        remove.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
        remove.contentTintColor = ChatTheme.secondaryText
        toolTip = isSelection ? "\(context.title)\nThis code goes along with your message." : "\(context.title)\nClaude is told that you have this file open."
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
