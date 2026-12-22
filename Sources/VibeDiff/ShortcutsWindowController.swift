import AppKit

/// All shortcuts by their menus, each to be changed with a click.
final class ShortcutsWindowController: NSWindowController {
    private let filter = QueryField(placeholder: "Search by name or keys")
    private let rows = NSStackView()
    private let message = NSTextField(labelWithString: "")
    private let resetButton = NSButton(title: "Restore Defaults", target: nil, action: nil)

    init() {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Keyboard Shortcuts"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.minSize = NSSize(width: 440, height: 300)
        super.init(window: window)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        rows.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 16, right: 20)
        filter.onChange = { [weak self] _ in self?.showRows() }
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        resetButton.target = self
        resetButton.action = #selector(resetAll(_:))
        let scroll = NSScrollView(), flipped = FlippedView(), content = NSView()
        scroll.documentView = flipped
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        flipped.translatesAutoresizingMaskIntoConstraints = false
        rows.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(rows)
        for view in [filter, scroll, message, resetButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            filter.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            filter.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), filter.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 10), scroll.bottomAnchor.constraint(equalTo: resetButton.topAnchor, constant: -10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            flipped.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), flipped.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), flipped.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: flipped.topAnchor), rows.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: flipped.leadingAnchor), rows.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            resetButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20), resetButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            message.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), message.centerYAnchor.constraint(equalTo: resetButton.centerYAnchor),
            message.trailingAnchor.constraint(lessThanOrEqualTo: resetButton.leadingAnchor, constant: -12),
        ])
        window.contentView = content
        window.setContentSize(NSSize(width: 520, height: 600))
        window.center()
        NotificationCenter.default.addObserver(self, selector: #selector(shortcutsChanged(_:)), name: Shortcuts.changed, object: nil)
        showRows()
        showChanges()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var resets: [(entry: Shortcuts.Entry, button: NSButton)] = []

    private func showRows() {
        let typed = filter.stringValue.trimmingCharacters(in: .whitespaces)
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        resets = []
        var group = ""
        for entry in Shortcuts.shared.listed {
            guard typed.isEmpty || entry.title.localizedCaseInsensitiveContains(typed) || Shortcuts.shared.shortcut(of: entry)?.text.localizedCaseInsensitiveContains(typed) == true else { continue }
            if entry.group != group {
                group = entry.group
                let title = NSTextField(labelWithString: group)
                title.font = .systemFont(ofSize: 13, weight: .semibold)
                if let last = rows.arrangedSubviews.last { rows.setCustomSpacing(18, after: last) }
                rows.addArrangedSubview(title)
            }
            let row = ShortcutRow(entry) { [weak self] in self?.message.stringValue = $0 ?? "" }
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -40).isActive = true
        }
    }

    @objc private func shortcutsChanged(_ note: Notification) { showChanges() }
    private func showChanges() { resetButton.isEnabled = Shortcuts.shared.hasChanges }
    @objc private func resetAll(_ sender: Any?) { Shortcuts.shared.resetAll() }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// The name of an action, its shortcut, and an arrow back to the usual one once it is another.
final class ShortcutRow: NSStackView {
    private let entry: Shortcuts.Entry
    let field: ShortcutField
    private let back = IconButton("arrow.uturn.backward", "Back to the usual keys", size: 22, pointSize: 11)

    init(_ entry: Shortcuts.Entry, title: String? = nil, onMessage: @escaping (String?) -> Void) {
        self.entry = entry
        field = ShortcutField(entry)
        super.init(frame: .zero)
        field.onMessage = onMessage
        let label = NSTextField(labelWithString: title ?? entry.title)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        back.target = self
        back.action = #selector(reset(_:))
        spacing = 8
        for view in [label, back, field] as [NSView] { addArrangedSubview(view) }
        detachesHiddenViews = false
        NotificationCenter.default.addObserver(self, selector: #selector(shortcutsChanged(_:)), name: Shortcuts.changed, object: nil)
        showBack()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func shortcutsChanged(_ note: Notification) { showBack() }
    private func showBack() {
        back.isHidden = !Shortcuts.shared.isChanged(entry)
        back.toolTip = "Back to \(entry.usual?.text ?? "no shortcut")"
    }
    @objc private func reset(_ sender: Any?) { Shortcuts.shared.reset(entry) }
}
