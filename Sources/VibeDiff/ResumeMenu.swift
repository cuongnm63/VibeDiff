import AppKit
import VibeDiffCore

/// The earlier conversations of the project, above the input; `/resume` opens it. It has the keyboard, and typing filters it.
final class ResumeMenu: NSView {
    private static let visibleRows = 10

    let list = FilterListView(twoLines: false, label: "Earlier conversations")
    private let title = NSTextField(labelWithString: "Resume a conversation")
    private var height: NSLayoutConstraint!
    private var conversations: [EarlierConversation] = []
    var onChoose: (EarlierConversation) -> Void = { _ in }
    var onClose: () -> Void = {}

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        title.font = ChatTheme.small
        title.textColor = ChatTheme.secondaryText
        list.emptyText = "Loading\u{2026}"
        list.onChoose = { [weak self] row in if let self, let chosen = conversations.first(where: { $0.id == row.id }) { onChoose(chosen) } }
        list.onCancel = { [weak self] in self?.onClose() }
        list.onResize = { [weak self] in self?.fit() }
        for view in [title, list] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        height = list.heightAnchor.constraint(equalToConstant: 40)
        // A low pane shows fewer rows.
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            list.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            list.leadingAnchor.constraint(equalTo: leadingAnchor),
            list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottomAnchor),
            height,
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `note` says what keeps one from being chosen here, such as another window.
    func show(_ conversations: [EarlierConversation], note: (EarlierConversation) -> String?) {
        self.conversations = conversations
        list.emptyText = "This project has no earlier conversations."
        list.rows = conversations.map { one in
            .init(id: one.id, title: one.title, toolTip: one.date.formatted(date: .abbreviated, time: .shortened),
                  trailing: [note(one), one.date.formatted(.relative(presentation: .named))].compactMap(\.self).joined(separator: "  \u{00B7}  "))
        }
    }

    private func fit() { height?.constant = list.fittingHeight(rows: Self.visibleRows) }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.cardBackground.cgColor
        layer?.borderColor = ChatTheme.cardBorder.cgColor
    }
}
