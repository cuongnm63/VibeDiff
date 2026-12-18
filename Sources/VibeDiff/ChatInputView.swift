import AppKit

/// The message field: Return sends, Shift-Return adds a line, and Return while an input method composes only commits.
final class ChatInputTextView: NSTextView {
    var onReturn: (() -> Void)?
    var onTextChange: (() -> Void)?
    private var commitsOnly = false

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 36 || event.keyCode == 76 else { return super.keyDown(with: event) }
        if hasMarkedText() {
            // The input method takes the key; without one, the newline it becomes is dropped below.
            commitsOnly = true
            super.keyDown(with: event)
            commitsOnly = false
            if hasMarkedText() { unmarkText() }
            return
        }
        if event.modifierFlags.contains(.shift) {
            insertText("\n", replacementRange: selectedRange())
        } else {
            onReturn?()
        }
    }

    override func insertNewline(_ sender: Any?) {
        if commitsOnly {
            unmarkText()
            return
        }
        super.insertNewline(sender)
    }

    override func didChangeText() {
        super.didChangeText()
        onTextChange?()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let origin = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        NSAttributedString(string: "Message Claude", attributes: [
            .font: font ?? ChatTheme.body, .foregroundColor: NSColor.placeholderTextColor,
        ]).draw(at: origin)
    }
}

/// The input under the conversation: a field of one to eight lines and a button that sends, or stops a running turn.
final class ChatInputView: NSView {
    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    var isBusy = false {
        didSet { sendButton.title = isBusy ? "Stop" : "Send" }
    }
    let textView = ChatInputTextView(usingTextLayoutManager: true)
    let sendButton = NSButton(title: "Send", target: nil, action: nil)

    private let scroll = NSScrollView()
    private let box = InputBox()
    private var heightConstraint: NSLayoutConstraint!
    private static let maxLines = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func clear() {
        textView.string = ""
        updateHeight()
    }

    private func build() {
        textView.font = ChatTheme.body
        textView.textColor = ChatTheme.text
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Message")
        textView.onReturn = { [weak self] in self?.send() }
        textView.onTextChange = { [weak self] in self?.updateHeight() }

        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        sendButton.bezelStyle = .push
        sendButton.target = self
        sendButton.action = #selector(buttonPressed(_:))
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        box.wantsLayer = true
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        box.addSubview(sendButton)
        addSubview(box)
        heightConstraint = scroll.heightAnchor.constraint(equalToConstant: Self.lineHeight + 4)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ChatTheme.margin - 4),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(ChatTheme.margin - 4)),
            box.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            heightConstraint,
            sendButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            sendButton.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            sendButton.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
        ])
    }

    private static var lineHeight: CGFloat { ceil(ChatTheme.body.ascender - ChatTheme.body.descender + ChatTheme.body.leading) }

    private func updateHeight() {
        var height = Self.lineHeight
        if let manager = textView.textLayoutManager {
            manager.ensureLayout(for: manager.documentRange)
            height = max(height, manager.usageBoundsForTextContainer.height)
        }
        heightConstraint.constant = min(height, Self.lineHeight * CGFloat(Self.maxLines)) + 4
        textView.needsDisplay = true
    }

    @objc private func buttonPressed(_ sender: Any?) {
        if isBusy { onStop?() } else { send() }
    }

    private func send() {
        let text = textView.string
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSend?(text)
    }
}

private final class InputBox: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.inputBackground.cgColor
        layer?.borderColor = ChatTheme.inputBorder.cgColor
    }
}
