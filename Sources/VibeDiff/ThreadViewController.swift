import AppKit
import VibeDiffCore

/// In a popover at a line of a pull request: what was said about it, and a box to say more.
final class ThreadViewController: NSViewController {
    private static let width: CGFloat = 400
    private static let tallest: CGFloat = 300

    private let heading: String
    private(set) var comments: [PullRequestThread.Comment] = []
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private lazy var listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
    let textView = CommitTextView(usingTextLayoutManager: true)
    let sendButton = NSButton(title: "Comment", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    let resolveButton = NSButton(title: "Resolve", target: nil, action: nil)
    /// Whether the thread is resolved; nil without one, or if the user may not change it.
    var isResolved: Bool? { didSet { enable() } }
    var onResolve: (Bool) -> Void = { _ in }
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    var onSend: (String) -> Void = { _ in }
    var onCancel: () -> Void = {}
    var onTextChange: (String) -> Void = { _ in }
    var isSending = false {
        didSet {
            sendButton.title = isSending ? "Sending\u{2026}" : comments.isEmpty ? "Comment" : "Reply"
            enable()
        }
    }

    var text: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(title: String, draft: String) {
        heading = title
        super.init(nibName: nil, bundle: nil)
        textView.string = draft
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let title = NSTextField(labelWithAttributedString: PullRequestLook.text(heading, weight: .medium, color: .secondaryLabelColor))
        title.lineBreakMode = .byTruncatingHead
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 14
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        textView.setUpPlainText(font: ChatTheme.body, color: ChatTheme.text)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.onCommit = { [weak self] in self?.send(nil) }
        textView.onClose = { [weak self] in self?.onCancel() }
        textView.onTextChange = { [weak self] in
            guard let self else { return }
            enable()
            onTextChange(textView.string)
        }
        let field = NSScrollView()
        field.documentView = textView
        field.drawsBackground = false
        field.hasVerticalScroller = true
        field.autohidesScrollers = true
        let box = InputBox()
        box.wantsLayer = true
        box.cornerRadius = 8
        box.addSubview(field)
        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        for (button, action) in [(sendButton, #selector(send(_:))), (cancelButton, #selector(cancel(_:))), (resolveButton, #selector(resolve(_:)))] {
            button.bezelStyle = .push
            button.target = self
            button.action = action
            button.refusesFirstResponder = true
        }
        sendButton.toolTip = "Send (\u{2318}\u{21A9})"
        sendButton.bezelColor = .controlAccentColor
        let space = NSView()
        space.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let buttons = NSStackView(views: [resolveButton, space, cancelButton, sendButton])
        let stack = NSStackView(views: [title, scroll, box, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        field.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            listHeight,
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            box.heightAnchor.constraint(equalToConstant: 64),
            field.topAnchor.constraint(equalTo: box.topAnchor, constant: 5),
            field.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -5),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
        ] + [title, scroll, box, errorLabel, buttons].map { $0.widthAnchor.constraint(equalToConstant: Self.width - 28) })
        view = stack
        showComments()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
    }

    /// Also while it is open; what is being typed stays.
    func show(_ new: [PullRequestThread.Comment]) {
        guard new != comments else { return }
        comments = new
        if isViewLoaded { showComments() }
    }

    private func showComments() {
        textView.placeholder = comments.isEmpty ? "Leave a comment" : "Reply"
        textView.setAccessibilityLabel(comments.isEmpty ? "Comment on this line" : "Reply")
        textView.needsDisplay = true
        isSending = { isSending }()
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for comment in comments {
            let line = NSMutableAttributedString(attributedString: PullRequestLook.text(comment.author, weight: .semibold))
            line.append(PullRequestLook.text("  \u{00B7}  \(ReviewLook.age(comment.date))", color: .tertiaryLabelColor))
            let top = NSStackView(views: [NSImageView(image: Avatar.image(comment.author, size: 16)), NSTextField(labelWithAttributedString: line)])
            top.spacing = 6
            let row = NSStackView(views: [top, TextBlock(ReviewText.render(comment.body))])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 4
            list.addArrangedSubview(row)
            NSLayoutConstraint.activate([row.widthAnchor.constraint(equalTo: list.widthAnchor), row.arrangedSubviews[1].widthAnchor.constraint(equalTo: row.widthAnchor)])
        }
        scroll.isHidden = comments.isEmpty
        // The text blocks know their height once they have their width.
        for _ in 0..<2 { view.layoutSubtreeIfNeeded() }
        listHeight.constant = min(list.fittingSize.height, Self.tallest)
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
        if let last = list.arrangedSubviews.last { last.scrollToVisible(last.bounds) }
    }

    private func enable() {
        sendButton.isEnabled = !text.isEmpty && !isSending
        resolveButton.isHidden = isResolved == nil
        resolveButton.isEnabled = !isSending
        resolveButton.title = isResolved == true ? "Reopen" : "Resolve"
        textView.isEditable = !isSending
    }

    func fail(_ reason: String) {
        errorLabel.stringValue = reason
        errorLabel.isHidden = false
        preferredContentSize = view.fittingSize
    }

    @objc private func send(_ sender: Any?) {
        guard sendButton.isEnabled else { return NSSound.beep() }
        errorLabel.isHidden = true
        onSend(text)
    }

    @objc private func resolve(_ sender: Any?) {
        guard let isResolved, !isSending else { return }
        errorLabel.isHidden = true
        onResolve(!isResolved)
    }

    @objc private func cancel(_ sender: Any?) { onCancel() }
}
