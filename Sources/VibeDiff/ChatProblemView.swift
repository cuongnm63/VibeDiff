import AppKit
import VibeDiffCore

/// Why Claude Code cannot go on, and what can be done about it; shown above the input.
final class ChatProblemView: NSView {
    let message = NSTextField(wrappingLabelWithString: "")
    let detailsButton = NSButton(title: "Show Error Output", target: nil, action: nil)
    /// The last lines of Claude Code's error output, shown on request.
    let details = NSTextField(wrappingLabelWithString: "")
    var onShowTerminal: (() -> Void)?
    var onRestart: (() -> Void)?
    var onLogIn: (() -> Void)?
    private let buttonRow = NSStackView()

    var buttons: [NSButton] { buttonRow.arrangedSubviews.compactMap { $0 as? NSButton } }
    var isShown: Bool { superview != nil && !isHiddenOrHasHiddenAncestor }

    override init(frame: NSRect) {
        super.init(frame: frame)
        message.font = ChatTheme.body
        message.textColor = ChatTheme.text
        message.isSelectable = true
        details.font = ChatTheme.code(ChatTheme.smallSize)
        details.textColor = ChatTheme.secondaryText
        details.isSelectable = true
        details.lineBreakMode = .byCharWrapping
        detailsButton.isBordered = false
        detailsButton.font = ChatTheme.small
        detailsButton.contentTintColor = ChatTheme.link
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails(_:))
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let stack = NSStackView(views: [message, detailsButton, details, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: ChatTheme.margin, bottom: 10, right: ChatTheme.margin)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * ChatTheme.margin),
            details.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * ChatTheme.margin),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Claude Code problem")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        ChatTheme.cardBackground.setFill()
        bounds.fill()
        ChatTheme.separator.setFill()
        NSRect(x: 0, y: isFlipped ? 0 : bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    func show(_ problem: ChatProblem) {
        let showTerminal = ("Show Terminal", #selector(showTerminal(_:)))
        let text: String, actions: [(String, Selector)]
        var output = ""
        switch problem {
        case .claudeNotFound:
            text = "Claude Code was not found. Install it, or check that your shell's PATH includes it."
            actions = [showTerminal, ("Try Again", #selector(restart(_:)))]
        case .notLoggedIn:
            text = "Claude Code is not logged in. Log in, then send your message again."
            actions = [("Log In", #selector(logIn(_:))), showTerminal]
        case .stopped(let exitCode, let errorOutput):
            text = exitCode.map { "Claude Code stopped (exit code \($0))." } ?? "Claude Code was stopped by a signal."
            output = errorOutput
            actions = [("Restart", #selector(restart(_:)))]
        case .failedToStart(let reason):
            text = "Claude Code could not start: \(reason)"
            actions = [showTerminal, ("Try Again", #selector(restart(_:)))]
        }
        message.stringValue = text
        details.stringValue = output
        details.isHidden = true
        detailsButton.isHidden = output.isEmpty
        detailsButton.title = "Show Error Output"
        buttonRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (title, action) in actions {
            let button = NSButton(title: title, target: self, action: action)
            button.controlSize = .small
            buttonRow.addArrangedSubview(button)
        }
    }

    @objc private func toggleDetails(_ sender: Any?) {
        details.isHidden.toggle()
        detailsButton.title = details.isHidden ? "Show Error Output" : "Hide Error Output"
    }

    @objc private func showTerminal(_ sender: Any?) { onShowTerminal?() }
    @objc private func logIn(_ sender: Any?) { onLogIn?() }
    @objc private func restart(_ sender: Any?) { onRestart?() }
}
