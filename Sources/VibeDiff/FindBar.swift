import AppKit
import VibeDiffCore

/// The bar above the code for finding text in the open file. It only shows and reports; `CodeViewController` does the finding.
final class FindBar: NSView {
    static let height: CGFloat = 36

    let field = QueryField(placeholder: "Find in file")
    private let countLabel = NSTextField(labelWithString: "")
    private let previousButton: NSButton
    private let nextButton: NSButton
    private let closeButton: NSButton
    var onStep: (ChangeNavigation.Direction) -> Void = { _ in }
    var onClose: () -> Void = {}

    var count: String {
        get { countLabel.stringValue }
        set { countLabel.stringValue = newValue }
    }

    init() {
        func button(_ symbol: String, _ label: String) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: nil, action: nil)
            button.isBordered = false
            button.toolTip = label
            button.refusesFirstResponder = true
            button.setContentHuggingPriority(.required, for: .horizontal)
            return button
        }
        previousButton = button("chevron.up", "Find Previous (\u{21E7}\u{2318}G)")
        nextButton = button("chevron.down", "Find Next (\u{2318}G)")
        closeButton = button("xmark", "Close (Esc)")
        super.init(frame: .zero)

        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setAccessibilityLabel("Matches")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.onCommand = { [weak self] command in
            switch command {
            case #selector(NSResponder.insertNewline(_:)): self?.onStep(.next)
            case #selector(NSResponder.cancelOperation(_:)): self?.onClose()
            default: return false
            }
            return true
        }
        for (button, action) in [(previousButton, #selector(stepBack(_:))), (nextButton, #selector(stepForward(_:))), (closeButton, #selector(close(_:)))] {
            button.target = self
            button.action = action
        }

        let stack = NSStackView(views: [field, countLabel, previousButton, nextButton, closeButton])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func stepBack(_ sender: Any?) { onStep(.previous) }
    @objc private func stepForward(_ sender: Any?) { onStep(.next) }
    @objc private func close(_ sender: Any?) { onClose() }

    override func draw(_ dirtyRect: NSRect) {
        // The dirty area can reach past the bar, over the header.
        Theme.background.setFill()
        bounds.fill()
        Theme.separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}
