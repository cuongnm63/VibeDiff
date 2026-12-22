import AppKit
import VibeDiffCore

/// A word in a rounded box, such as Resolved.
final class TagView: NSView {
    private let fill: NSColor

    init(_ text: String, color: NSColor = .secondaryLabelColor, symbol: String? = nil) {
        fill = color
        super.init(frame: .zero)
        let label = NSTextField(labelWithAttributedString: PullRequestLook.text(text, size: 12, weight: .medium, color: color))
        let stack = NSStackView(views: [symbol.flatMap { ReviewLook.symbol($0, color, size: 10) }.map { NSImageView(image: $0) }, label].compactMap(\.self))
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        fill.withAlphaComponent(0.12).setFill()
        box.fill()
    }
}

/// The lines a thread is about, as they were when it began.
final class ThreadCodeView: NSView {
    private static let lineHeight: CGFloat = 20, font = ChatTheme.code(13)
    private let lines: [PullRequestThread.Line]

    init(_ lines: [PullRequestThread.Line]) {
        self.lines = lines
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: CGFloat(lines.count) * Self.lineHeight).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 4
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(lines.map(\.text).joined(separator: "\n"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        let digits = CGFloat(String(lines.last?.number ?? 1).count), width = ("0" as NSString).size(withAttributes: [.font: Self.font]).width, gutter = digits * width + 24
        for (index, line) in lines.enumerated() {
            let row = NSRect(x: 0, y: CGFloat(index) * Self.lineHeight, width: bounds.width, height: Self.lineHeight)
            let mark: NSColor? = switch line.kind {
            case .added: Theme.addedMark
            case .removed: Theme.removedMark
            case .unchanged: nil
            }
            if let mark {
                (line.kind == .added ? Theme.addedRow : Theme.removedRow).setFill()
                row.fill()
                mark.setFill()
                NSRect(x: 0, y: row.minY, width: 2, height: row.height).fill()
            }
            let number = NSAttributedString(string: String(line.number), attributes: [.font: Self.font, .foregroundColor: mark ?? Theme.gutterText])
            number.draw(at: NSPoint(x: gutter - 12 - number.size().width, y: row.minY + 1))
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: line.text.replacingOccurrences(of: "\t", with: "    "), attributes: [.font: Self.font, .foregroundColor: Theme.text, .paragraphStyle: style])
                .draw(in: NSRect(x: gutter, y: row.minY + 1, width: bounds.width - gutter - 8, height: row.height))
        }
    }
}

/// A box to write in that grows with its text, with the arrow that sends it at the right.
final class ReplyBox: NSView {
    private static let line: CGFloat = 22, tallest: CGFloat = 132
    let textView = CommitTextView(usingTextLayoutManager: true)
    let sendButton: NSButton = SendCircle(), resolveButton: NSButton = PillButton("Resolve")
    private let avatar = NSImageView()
    private let scroll = NSScrollView()
    private lazy var heightConstraint = scroll.heightAnchor.constraint(equalToConstant: Self.line)
    var viewer = "" { didSet { if viewer != oldValue { avatar.image = Avatar.image(viewer, size: 18) } } }
    var isResolved = false { didSet { enable() } }
    var canResolve = true { didSet { enable() } }
    var isSending = false { didSet { enable() } }
    var onSend: () -> Void = {}
    /// To the other state, after the answer if there is one.
    var onResolve: () -> Void = {}
    var onTextChange: (String) -> Void = { _ in }

    var text: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(draft: String) {
        super.init(frame: .zero)
        textView.placeholder = "Leave a reply\u{2026}"
        textView.setUpPlainText(font: ChatTheme.body, color: ChatTheme.text)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.setAccessibilityLabel("Reply")
        textView.string = draft
        textView.onCommit = { [weak self] in if let self, sendButton.isEnabled { onSend() } else { NSSound.beep() } }
        textView.onTextChange = { [weak self] in
            guard let self else { return }
            enable()
            fit()
            onTextChange(textView.string)
        }
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        sendButton.setAccessibilityLabel("Reply")
        sendButton.toolTip = "Send the reply (\u{2318}\u{21A9})"
        for (button, action) in [(sendButton, #selector(send(_:))), (resolveButton, #selector(resolve(_:)))] {
            button.target = self
            button.action = action
        }
        for view in [avatar, scroll, resolveButton, sendButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor), avatar.topAnchor.constraint(equalTo: topAnchor, constant: 13),
            avatar.widthAnchor.constraint(equalToConstant: 18), avatar.heightAnchor.constraint(equalToConstant: 18),
            scroll.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 5), scroll.topAnchor.constraint(equalTo: topAnchor, constant: 11), heightConstraint,
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            scroll.trailingAnchor.constraint(equalTo: resolveButton.leadingAnchor, constant: -8),
            resolveButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8), resolveButton.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor), sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        enable()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        guard let layout = textView.textLayoutManager, textView.frame.width > 0 else { return }
        layout.ensureLayout(for: layout.documentRange)
        let height = min(Self.tallest, max(Self.line, ceil(layout.usageBoundsForTextContainer.height) + 4))
        if heightConstraint.constant != height { heightConstraint.constant = height }
    }

    private func enable() {
        let hasText = !text.isEmpty
        sendButton.isEnabled = hasText && !isSending
        textView.isEditable = !isSending
        resolveButton.isHidden = !canResolve
        resolveButton.isEnabled = !isSending
        resolveButton.title = (hasText ? "Reply & " : "") + (isResolved ? "Reopen" : "Resolve")
    }

    func clear(_ sent: String) {
        guard text == sent else { return }
        textView.string = ""
        textView.didChangeText()
    }

    @objc private func send(_ sender: Any?) { onSend() }
    @objc private func resolve(_ sender: Any?) { onResolve() }
}

/// What was said about some lines, as in Linear: the file, the code, the comments and a box to answer. A resolved one is closed until it is clicked.
final class ThreadCard: NSView {
    private(set) var thread: PullRequestThread
    /// Nobody says it again above the first comment of a review.
    private let author: String?
    private(set) var isOpen: Bool
    private let stack = NSStackView(), header = NSStackView(), content = NSStackView()
    let reply: ReplyBox
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    /// `text` is empty when it is only resolved or opened again; `resolves` is nil for an answer alone.
    var onSend: (_ text: String, _ resolves: Bool?, PullRequestThread) -> Void = { _, _, _ in }
    var onOpen: (PullRequestThread) -> Void = { _ in }
    var onSendToClaude: (PullRequestThread) -> Void = { _ in }

    init(_ thread: PullRequestThread, author: String?, viewer: String, draft: String) {
        self.thread = thread
        self.author = author
        isOpen = !thread.isResolved
        reply = ReplyBox(draft: draft)
        super.init(frame: .zero)
        wantsLayer = true
        reply.viewer = viewer
        reply.onSend = { [weak self] in if let self { onSend(reply.text, nil, self.thread) } }
        reply.onResolve = { [weak self] in if let self { onSend(reply.text, !self.thread.isResolved, self.thread) } }
        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        header.spacing = 7
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for view in [header, content, errorLabel, SeparatorLine(height: 1), reply] as [NSView] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        }
        stack.setCustomSpacing(4, after: header)
        stack.setCustomSpacing(0, after: stack.arrangedSubviews[3])
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 38),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        showThread()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = ChatTheme.cardBorder.withAlphaComponent(0.5).cgColor
        layer?.backgroundColor = Theme.threadCard.cgColor
    }

    /// What is typed stays, and whether it is open, unless it was resolved or opened again just now.
    func show(_ new: PullRequestThread) {
        guard new != thread else { return }
        if new.isResolved != thread.isResolved { isOpen = !new.isResolved }
        thread = new
        showThread()
    }

    var isSending: Bool {
        get { reply.isSending }
        set { reply.isSending = newValue }
    }

    func fail(_ reason: String?) {
        errorLabel.stringValue = reason ?? ""
        errorLabel.isHidden = reason == nil || !isOpen
    }

    private func showThread() {
        reply.isResolved = thread.isResolved
        reply.canResolve = thread.canResolve
        showHeader()
        for view in stack.arrangedSubviews.dropFirst() where view !== errorLabel { view.isHidden = !isOpen }
        if !isOpen { errorLabel.isHidden = true }
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard isOpen else { return }
        var views: [NSView] = thread.code.isEmpty ? [] : [ThreadCodeView(thread.code)]
        for (index, comment) in thread.comments.enumerated() {
            let text = TextBlock(ReviewText.render(comment.body))
            guard index > 0 || comment.author != author else { views.append(text); continue }
            let row = NSStackView(views: [Self.who(comment.author, comment.date), text])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 5
            text.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
            views.append(row)
        }
        for view in views {
            content.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
    }

    static func who(_ name: String, _ date: Date, _ tag: TagView? = nil) -> NSView {
        let line = NSMutableAttributedString(attributedString: PullRequestLook.text(name, weight: .semibold))
        line.append(PullRequestLook.text("  \(ReviewLook.age(date))", color: .tertiaryLabelColor))
        let label = PullRequestLook.line(line)
        label.toolTip = date.formatted(date: .abbreviated, time: .shortened)
        let stack = NSStackView(views: [NSImageView(image: Avatar.image(name, size: 18)), label, tag].compactMap(\.self))
        stack.spacing = 7
        return stack
    }

    private func showHeader() {
        header.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let path = thread.spot.path as NSString, folder = path.deletingLastPathComponent, line = thread.spot.lines
        let name = NSMutableAttributedString(attributedString: PullRequestLook.text(path.lastPathComponent, weight: .medium))
        let place = line.count > 1 ? "Lines \(line.lowerBound)\u{2013}\(line.upperBound)" : "Line \(line.lowerBound)"
        name.append(PullRequestLook.text((folder.isEmpty ? "" : "  \(folder)/") + "  \u{00B7}  \(place)", color: .secondaryLabelColor))
        let label = NSTextField(labelWithAttributedString: name)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = thread.spot.path
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(251), for: .horizontal)
        let space = NSView()
        space.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let claude = IconButton("paperplane", "Send to Claude", size: 24, pointSize: 12), open = IconButton("doc.text.magnifyingglass", "Show in the Diff", size: 24, pointSize: 12)
        let toggle = IconButton(isOpen ? "chevron.up" : "chevron.down", isOpen ? "Close" : "Open", size: 24, pointSize: 11)
        for (button, action) in [(claude, #selector(sendToClaude(_:))), (open, #selector(openCode(_:))), (toggle, #selector(toggle(_:)))] {
            button.target = self
            button.action = action
        }
        claude.contentTintColor = Theme.commentMark
        open.isHidden = thread.isOutdated
        let mark = ReviewLook.symbol(thread.isResolved ? "checkmark.bubble" : "bubble.left", .secondaryLabelColor, size: 13)
        for view in [mark.map { NSImageView(image: $0) }, label, thread.isResolved ? TagView("Resolved") : nil, thread.isOutdated ? TagView("Outdated", color: ReviewLook.running) : nil,
                     space, claude, open, toggle].compactMap(\.self) { header.addArrangedSubview(view) }
        header.setCustomSpacing(2, after: claude)
        header.setCustomSpacing(2, after: open)
    }

    @objc func toggle(_ sender: Any?) {
        isOpen.toggle()
        showThread()
    }

    override func mouseDown(with event: NSEvent) {
        if header.frame.contains(stack.convert(event.locationInWindow, from: nil)) { toggle(nil) } else { super.mouseDown(with: event) }
    }

    @objc private func openCode(_ sender: Any?) { onOpen(thread) }
    @objc private func sendToClaude(_ sender: Any?) { onSendToClaude(thread) }
}
