import AppKit
import VibeDiffCore

/// Holds a card view in the conversation text; TextKit 2 places the view where the attachment character is.
/// TextKit calls these classes on the main thread, but its methods are not marked so.
nonisolated final class ChatCardAttachment: NSTextAttachment {
    let card: ChatCardView

    init(card: ChatCardView) {
        self.card = card
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = ChatCardViewProvider(textAttachment: self, parentView: parentView,
                                            textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }
}

/// After a change TextKit makes a new provider for the same card, and only then takes the old one's view away: with the card itself as
/// that view, it would be gone from the new place too.
private final class CardHost: NSView {
    init(_ card: ChatCardView) {
        super.init(frame: card.frame)
        card.frame = bounds
        card.autoresizingMask = [.width, .height]
        addSubview(card)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

nonisolated final class ChatCardViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        let card = (textAttachment as? ChatCardAttachment)?.card
        view = MainActor.assumeIsolated { card.map(CardHost.init) }
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
                                   proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        guard let card = (textAttachment as? ChatCardAttachment)?.card else { return .zero }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let width = max(220, min(proposedLineFragment.width, textContainer?.size.width ?? proposedLineFragment.width) - 2 * padding - 1)
        let height = MainActor.assumeIsolated { card.height(forWidth: width) }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }
}

/// What was typed or chosen in an open card; the renderer keeps it per request, so a card rendered again shows it.
final class CardDraft {
    /// The reason for denying, or the comment for Keep Planning.
    var text = ""
    /// Chosen option labels and "Other" text, per question index.
    var chosen: [Int: Set<String>] = [:]
    var other: [Int: String] = [:]
}

/// A boxed question from Claude Code that stays until it is answered or withdrawn. No key answers it.
class ChatCardView: NSView {
    let request: PermissionRequest
    let title: String
    let draft: CardDraft
    /// Returns whether the answer was sent; if not, the buttons work again.
    var onAnswer: ((PermissionAnswer, String) -> Bool)?

    let stack = NSStackView()
    private var wrapping: [NSTextField] = []
    private var widthConstraint: NSLayoutConstraint?
    /// The text fields, in the order they were added; the same order in a card rendered again.
    private(set) var fields: [NSTextField] = []
    private var fieldChanges: [ObjectIdentifier: (String) -> Void] = [:]
    static let inset: CGFloat = 12

    init(request: PermissionRequest, title: String, draft: CardDraft) {
        self.request = request
        self.title = title
        self.draft = draft
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        wantsLayer = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.cardBackground.cgColor
        layer?.borderColor = ChatTheme.cardBorder.cgColor
    }

    override var isFlipped: Bool { true }

    func height(forWidth width: CGFloat) -> CGFloat {
        for label in wrapping { label.preferredMaxLayoutWidth = width - 2 * Self.inset }
        if let widthConstraint { widthConstraint.constant = width } else {
            widthConstraint = widthAnchor.constraint(equalToConstant: width)
            widthConstraint?.priority = .defaultHigh
            widthConstraint?.isActive = true
        }
        return ceil(fittingSize.height)
    }

    /// Controls that are off while an answer is being sent.
    var answerControls: [NSControl] { [] }

    /// Enables the controls again after an answer that could not be sent.
    func enableAnswerControls() {
        for control in answerControls { control.isEnabled = true }
    }

    func answer(_ answer: PermissionAnswer, _ summary: String) {
        for control in answerControls { control.isEnabled = false }
        if onAnswer?(answer, summary) != true { enableAnswerControls() }
    }

    // MARK: - Pieces

    func label(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        wrapping.append(field)
        return field
    }

    func add(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
    }

    /// A field as wide as the card; `changed` runs on every edit.
    func addField(_ field: NSTextField, placeholder: String, text: String, changed: @escaping (String) -> Void) {
        field.placeholderString = placeholder
        field.font = ChatTheme.small
        field.stringValue = text
        field.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        fields.append(field)
        fieldChanges[ObjectIdentifier(field)] = changed
        NotificationCenter.default.addObserver(self, selector: #selector(fieldChanged(_:)), name: NSControl.textDidChangeNotification, object: field)
    }

    @objc private func fieldChanged(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        fieldChanges[ObjectIdentifier(field)]?(field.stringValue)
    }

    func push(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .push
        button.controlSize = .regular
        return button
    }

    func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }
}
