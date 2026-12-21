import AppKit
import VibeDiffCore

/// Puts its views next to each other, in as many rows as they need.
final class FlowView: NSView {
    private let gap: NSSize
    private(set) var items: [NSView] = []
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)

    init(gap: NSSize) {
        self.gap = gap
        super.init(frame: .zero)
        height.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ views: [NSView]) {
        items.forEach { $0.removeFromSuperview() }
        items = views
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        place()
    }

    override func setFrameSize(_ size: NSSize) {
        let isNew = size.width != frame.width
        super.setFrameSize(size)
        if isNew { place() }
    }

    private func place() {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for item in items {
            var size = item.fittingSize
            if bounds.width > 0 { size.width = min(size.width, bounds.width) }
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += row + gap.height
                row = 0
            }
            item.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            x += size.width + gap.width
            row = max(row, size.height)
        }
        height.constant = y + row
    }
}

/// Rounded, with a picture and a short text.
final class PillView: NSView {
    private let onClick: (() -> Void)?

    init(image: NSImage?, text: NSAttributedString, trailing: NSImage? = nil, toolTip: String = "", onClick: (() -> Void)? = nil) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [image.map { NSImageView(image: $0) }, label, trailing.map { NSImageView(image: $0) }].compactMap(\.self))
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: image == nil ? 9 : 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24),
        ])
        self.toolTip = toolTip.isEmpty ? nil : toolTip
        setAccessibilityElement(true)
        setAccessibilityRole(onClick == nil ? .staticText : .button)
        setAccessibilityLabel([text.string, toolTip].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.backgroundColor = ChatTheme.bubble.cgColor
    }

    override func resetCursorRects() { if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) } }
    override func mouseDown(with event: NSEvent) { if let onClick { onClick() } else { super.mouseDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

/// Text that breaks at the width it gets.
final class TextBlock: NSTextField {
    init(_ text: NSAttributedString) {
        super.init(frame: .zero)
        isEditable = false
        isBordered = false
        drawsBackground = false
        isSelectable = true
        allowsEditingTextAttributes = true
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 0
        cell?.wraps = true
        cell?.isScrollable = false
        attributedStringValue = text
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard preferredMaxLayoutWidth != size.width else { return }
        preferredMaxLayoutWidth = size.width
        invalidateIntrinsicContentSize()
    }
}

/// A file with how much of it changed. A click opens its diff.
final class PullFileRow: NSView {
    let file: PullRequestFile
    private let onOpen: () -> Void
    private var isHovered = false { didSet { needsDisplay = true } }

    init(_ file: PullRequestFile, onOpen: @escaping () -> Void) {
        self.file = file
        self.onOpen = onOpen
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        toolTip = (file.file.oldPath.map { "\($0) \u{2192} \(file.file.path)" } ?? file.file.path) + (FileMark(file.file).map { "\n" + $0.meaning } ?? "")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(file.file.path), \(file.additions) added, \(file.deletions) removed")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) { onOpen() }
    override func accessibilityPerformPress() -> Bool { onOpen(); return true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseEnteredAndExited, .activeInActiveApp])
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            ChatTheme.bubble.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        let counts = PullRequestLook.counts(file.additions, file.deletions), width = counts.size().width
        counts.draw(at: NSPoint(x: bounds.maxX - 8 - width, y: bounds.midY - counts.size().height / 2))
        FileIcons.image(of: file.file.path).draw(in: NSRect(x: 8, y: bounds.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let path = file.file.path as NSString, folder = path.deletingLastPathComponent, style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        let name = NSMutableAttributedString(string: folder.isEmpty ? "" : folder + "/", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
        name.append(NSAttributedString(string: path.lastPathComponent, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: (FileMark(file.file) ?? .modified).color]))
        name.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: name.length))
        name.draw(with: NSRect(x: 30, y: bounds.midY - name.size().height / 2, width: max(0, bounds.width - 30 - 16 - width), height: name.size().height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

enum PullRequestLook {
    static func text(_ string: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    static func counts(_ additions: Int, _ deletions: Int) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let text = NSMutableAttributedString(string: "+\(additions)", attributes: [.font: font, .foregroundColor: Theme.addedMark])
        text.append(NSAttributedString(string: "  \u{2212}\(deletions)", attributes: [.font: font, .foregroundColor: Theme.removedMark]))
        return text
    }

    static func checks(_ checks: [PullRequestCheck]) -> (symbol: String, color: NSColor, text: String) {
        let failed = checks.count { $0.state == .failed }, running = checks.count { $0.state == .running }, passed = checks.count { $0.state == .passed }
        if failed > 0 { return ("xmark.circle.fill", ReviewLook.closed, "\(failed) \(failed == 1 ? "check" : "checks") failed") }
        if running > 0 { return ("clock", ReviewLook.running, "\(running) \(running == 1 ? "check" : "checks") running") }
        return ("checkmark.circle.fill", ReviewLook.open, "\(passed) \(passed == 1 ? "check" : "checks") passed")
    }

    static func symbol(_ state: CheckState) -> (String, NSColor) {
        switch state {
        case .passed: ("checkmark.circle.fill", ReviewLook.open)
        case .failed: ("xmark.circle.fill", ReviewLook.closed)
        case .running: ("clock", ReviewLook.running)
        case .skipped: ("minus.circle", .secondaryLabelColor)
        }
    }

    static func symbol(_ state: ReviewState?) -> NSImage? {
        switch state {
        case .approved: ReviewLook.symbol("checkmark", ReviewLook.open, size: 10, weight: .bold)
        case .changesRequested: ReviewLook.symbol("exclamationmark", ReviewLook.closed, size: 10, weight: .bold)
        case .commented: ReviewLook.symbol("bubble.left", .secondaryLabelColor, size: 9)
        default: nil
        }
    }
}

/// What the user says, with the three ways to send it.
final class ReviewComposer: NSView {
    let textView = CommitTextView(usingTextLayoutManager: true)
    let commentButton = NSButton(title: "Comment", target: nil, action: nil)
    let changesButton = NSButton(title: "Request Changes", target: nil, action: nil)
    let approveButton = NSButton(title: "Approve", target: nil, action: nil)
    let hintLabel = NSTextField(labelWithString: "")
    var onSend: (ReviewAnswer) -> Void = { _ in }
    var onTextChange: (String) -> Void = { _ in }
    private var canReview = false, canComment = false, isApproved = false
    var isSending = false { didSet { enable() } }

    var text: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init() {
        super.init(frame: .zero)
        textView.placeholder = "Leave a comment"
        textView.setUpPlainText(font: ChatTheme.body, color: ChatTheme.text)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.setAccessibilityLabel("Comment on the pull request")
        textView.onCommit = { [weak self] in if let self, commentButton.isEnabled { onSend(.comment) } else { NSSound.beep() } }
        textView.onTextChange = { [weak self] in
            guard let self else { return }
            enable()
            onTextChange(textView.string)
        }
        for (button, action) in [(commentButton, #selector(comment(_:))), (changesButton, #selector(requestChanges(_:))), (approveButton, #selector(approve(_:)))] {
            button.bezelStyle = .push
            button.target = self
            button.action = action
            button.refusesFirstResponder = true
        }
        approveButton.bezelColor = NSColor(srgbRed: 0.12, green: 0.52, blue: 0.25, alpha: 1)
        commentButton.toolTip = "Send the comment (\u{2318}\u{21A9})"
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let box = InputBox()
        box.wantsLayer = true
        box.cornerRadius = 8
        box.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let buttons = NSStackView(views: [hintLabel, commentButton, changesButton, approveButton])
        buttons.spacing = 8
        hintLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        for view in [box, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.heightAnchor.constraint(equalToConstant: 58),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 5),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -5),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            buttons.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        show(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ pull: PullRequestDetails?) {
        let isOpen = pull.map { $0.summary.state == .open || $0.summary.state == .draft } ?? false
        canComment = pull != nil
        canReview = isOpen && pull?.isOwn == false
        isApproved = isOpen && pull?.isApprovedByViewer == true
        hintLabel.stringValue = pull == nil ? "" : !isOpen ? "It is not open any more." : pull?.isOwn == true ? "You cannot review your own \(pull?.id.service.request ?? "pull request")." : ""
        approveButton.title = isApproved ? "Approved" : "Approve"
        enable()
    }

    private func enable() {
        let hasText = !text.isEmpty
        commentButton.isEnabled = canComment && hasText && !isSending
        // GitHub refuses it without a reason.
        changesButton.isEnabled = canReview && hasText && !isSending
        changesButton.toolTip = hasText ? nil : "Write what should change first"
        approveButton.isEnabled = canReview && !isSending && !isApproved
        textView.isEditable = canComment && !isSending
    }

    /// Empties what was sent, unless something else was typed since.
    func clear(_ sent: String) {
        guard text == sent else { return }
        textView.string = ""
        textView.didChangeText()
    }

    @objc private func comment(_ sender: Any?) { onSend(.comment) }
    @objc private func requestChanges(_ sender: Any?) { onSend(.requestChanges) }
    @objc private func approve(_ sender: Any?) { onSend(.approve) }
}

final class InputBox: NSView {
    var cornerRadius: CGFloat = 10
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.inputBackground.cgColor
        layer?.borderColor = ChatTheme.inputBorder.cgColor
    }
}
