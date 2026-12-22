import AppKit

/// The message of a commit: Command-Return commits, Escape closes.
final class CommitTextView: PlaceholderTextView {
    var onCommit: () -> Void = {}
    var onClose: () -> Void = {}
    var onTextChange: () -> Void = {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        guard window?.firstResponder === self, flags == .command, [36, 76].contains(event.keyCode), !hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        onCommit()
        return true
    }

    override func cancelOperation(_ sender: Any?) { onClose() }

    override func didChangeText() {
        super.didChangeText()
        onTextChange()
        needsDisplay = true
    }
}

/// Below the changes: how many files are checked, the message, and the buttons that commit.
final class CommitView: NSView {
    /// With true, to push afterwards.
    var onCommit: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// The box for all files was clicked.
    var onCheckAll: () -> Void = {}
    let textView = CommitTextView(usingTextLayoutManager: true)
    let allBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    /// Puts it into the latest commit.
    let amendBox = NSButton(checkboxWithTitle: "Amend", target: nil, action: nil)
    var onAmend: (Bool) -> Void = { _ in }
    var amends: Bool { amendBox.state == .on }
    let commitButton = NSButton(title: "Commit", target: nil, action: nil)
    let pushButton = NSButton(title: "Commit and Push\u{2026}", target: nil, action: nil)
    private var checked = 0, total = 0, canRun = false, canPush = false

    var message: String { textView.string }

    init() {
        super.init(frame: .zero)
        textView.placeholder = "Commit message"
        textView.setUpPlainText(font: .systemFont(ofSize: 13), color: .labelColor)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.setAccessibilityLabel("Commit message")
        textView.onCommit = { [weak self] in if let self, commitButton.isEnabled { onCommit(false) } else { NSSound.beep() } }
        textView.onClose = { [weak self] in self?.onClose() }
        textView.onTextChange = { [weak self] in self?.enable() }

        allBox.allowsMixedState = true
        allBox.font = .systemFont(ofSize: 13)
        allBox.target = self
        allBox.action = #selector(allClicked(_:))
        allBox.toolTip = "Choose all files, or none"
        let close = IconButton("xmark", "Close", size: 18, pointSize: 10, weight: .medium)
        close.target = self
        close.action = #selector(closeClicked(_:))
        close.toolTip = "Close without committing (Esc); the message stays"
        for (button, action) in [(commitButton, #selector(commitClicked(_:))), (pushButton, #selector(pushClicked(_:)))] {
            button.bezelStyle = .push
            button.target = self
            button.action = action
        }
        amendBox.font = .systemFont(ofSize: 13)
        amendBox.target = self
        amendBox.action = #selector(amendClicked(_:))
        amendBox.toolTip = "Change the latest commit instead of making a new one. If it was pushed, the next push has to be forced."
        commitButton.toolTip = "Commit (\u{2318}\u{21A9} in the message)"
        pushButton.toolTip = "Commit, then show what would be pushed and ask"
        pushButton.cell?.lineBreakMode = .byTruncatingTail
        pushButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [allBox, amendBox, close, commitButton, pushButton] { button.refusesFirstResponder = true }

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let box = InputBox()
        box.wantsLayer = true
        box.cornerRadius = 6
        box.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        for view in [allBox, amendBox, close, box, commitButton, pushButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            allBox.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            allBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            allBox.trailingAnchor.constraint(lessThanOrEqualTo: amendBox.leadingAnchor, constant: -6),
            amendBox.centerYAnchor.constraint(equalTo: allBox.centerYAnchor),
            amendBox.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -8),
            close.centerYAnchor.constraint(equalTo: allBox.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            box.topAnchor.constraint(equalTo: allBox.bottomAnchor, constant: 8),
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            box.heightAnchor.constraint(equalToConstant: 88),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            commitButton.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 8),
            commitButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            commitButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            pushButton.centerYAnchor.constraint(equalTo: commitButton.centerYAnchor),
            pushButton.leadingAnchor.constraint(equalTo: commitButton.trailingAnchor, constant: 6),
            pushButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(checked: Int, of total: Int, canRun: Bool, canPush: Bool) {
        (self.checked, self.total, self.canRun, self.canPush) = (checked, total, canRun, canPush)
        allBox.title = "\(checked) of \(total) \(total == 1 ? "file" : "files")"
        allBox.state = checked == 0 ? .off : checked == total ? .on : .mixed
        enable()
    }

    private func enable() {
        commitButton.isEnabled = canRun && (checked > 0 || amends) && message.contains { !$0.isWhitespace }
        pushButton.isEnabled = commitButton.isEnabled && canPush
    }

    /// Empties the message that was committed, unless another was typed since.
    func clear(_ message: String) {
        guard textView.string == message else { return }
        // As typing does, so that Undo brings it back.
        textView.insertText("", replacementRange: NSRange(location: 0, length: (message as NSString).length))
    }

    func focus() { window?.makeFirstResponder(textView) }

    @objc private func allClicked(_ sender: Any?) {
        // What is shown follows the files, not the click.
        show(checked: checked, of: total, canRun: canRun, canPush: canPush)
        onCheckAll()
    }
    /// The message of the latest commit, if none was typed; taken out again with the box.
    func amend(_ isOn: Bool, latest: String?) {
        amendBox.state = isOn ? .on : .off
        commitButton.title = isOn ? "Amend" : "Commit"
        pushButton.title = isOn ? "Amend and Push\u{2026}" : "Commit and Push\u{2026}"
        if let latest {
            if isOn, !message.contains(where: { !$0.isWhitespace }) { textView.string = latest } else if !isOn, message == latest { textView.string = "" }
            textView.didChangeText()
        }
        enable()
    }

    @objc private func amendClicked(_ sender: Any?) {
        enable()
        onAmend(amends)
    }
    @objc private func commitClicked(_ sender: Any?) { onCommit(false) }
    @objc private func pushClicked(_ sender: Any?) { onCommit(true) }
    @objc private func closeClicked(_ sender: Any?) { onClose() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.separator.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}
