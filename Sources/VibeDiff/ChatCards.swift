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

nonisolated final class ChatCardViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        view = (textAttachment as? ChatCardAttachment)?.card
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

/// A permission question: what the tool wants to do, and Allow, Allow Always and Deny. No key answers it.
final class ChatCardView: NSView {
    let request: PermissionRequest
    let title: String
    let allowButton = NSButton(title: "Allow", target: nil, action: nil)
    let allowAlwaysButton = NSButton(title: "Allow Always", target: nil, action: nil)
    let denyButton = NSButton(title: "Deny", target: nil, action: nil)
    let reasonField = NSTextField()
    /// What Allow Always does, one line per suggestion; empty when the button is hidden.
    let alwaysText: String
    /// Returns whether the answer was sent; if not, the buttons work again.
    var onAnswer: ((PermissionAnswer, String) -> Bool)?

    private let stack = NSStackView()
    private var wrapping: [NSTextField] = []
    private var widthConstraint: NSLayoutConstraint?
    private static let inset: CGFloat = 12

    init(request: PermissionRequest, title: String) {
        self.request = request
        self.title = title
        let offersAlways = !request.suggestions.isEmpty
            && !request.suggestions.contains { $0["mode"]?.stringValue == "bypassPermissions" }
        alwaysText = offersAlways ? request.suggestions.map(PermissionSuggestionText.describe).joined(separator: "\n") : ""
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        wantsLayer = true
        build(offersAlways: offersAlways)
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

    private func build(offersAlways: Bool) {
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

        add(label(title, font: ChatTheme.title, color: ChatTheme.text))
        if let description = request.description, !description.isEmpty, !title.hasSuffix(description) {
            add(label(description, font: ChatTheme.small, color: ChatTheme.secondaryText))
        }
        if let path = request.blockedPath {
            add(label("Blocked path: \(path)", font: ChatTheme.small, color: ChatTheme.secondaryText))
        }
        let detail = Self.detail(request)
        if !detail.isEmpty {
            let field = label(detail, font: ChatTheme.code(11), color: ChatTheme.text)
            field.isSelectable = true
            add(field)
        }
        if offersAlways {
            add(label("Allow Always: " + alwaysText.replacingOccurrences(of: "\n", with: "; "),
                      font: ChatTheme.small, color: ChatTheme.secondaryText))
        }

        reasonField.placeholderString = "Reason for denying (optional)"
        reasonField.font = ChatTheme.small
        reasonField.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(reasonField)
        reasonField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let buttons = NSStackView(views: [allowButton, allowAlwaysButton, denyButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        for button in [allowButton, allowAlwaysButton, denyButton] {
            button.bezelStyle = .push
            button.controlSize = .regular
            button.target = self
        }
        allowButton.action = #selector(allow(_:))
        allowAlwaysButton.action = #selector(allowAlways(_:))
        denyButton.action = #selector(deny(_:))
        allowAlwaysButton.isHidden = !offersAlways
        stack.addArrangedSubview(buttons)
    }

    private func label(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        wrapping.append(field)
        return field
    }

    private func add(_ field: NSTextField) {
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
    }

    /// The input as the card shows it: the command, the new content, or the changed text; at most 12 lines.
    static func detail(_ request: PermissionRequest) -> String {
        let input = request.input
        let text: String
        switch request.toolName {
        case "Write": text = input["content"]?.stringValue ?? ""
        case "Edit":
            let old = (input["old_string"]?.stringValue ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "- " + $0 }
            let new = (input["new_string"]?.stringValue ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "+ " + $0 }
            text = (old + new).joined(separator: "\n")
        default: text = ChatRenderer.inputText(name: request.toolName, input: input)
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.prefix(12).joined(separator: "\n")
        return lines.count > 12 ? shown + "\n\u{2026}" : shown.trimmingCharacters(in: .newlines)
    }

    @objc private func allow(_ sender: Any?) {
        answer(.allow(input: request.input), "Allowed \(title)")
    }

    @objc private func allowAlways(_ sender: Any?) {
        answer(.allow(input: request.input, permissions: request.suggestions), "Always allowed \(title)")
    }

    @objc private func deny(_ sender: Any?) {
        let reason = reasonField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        answer(.deny(message: reason.isEmpty ? "The user denied this request." : reason),
               reason.isEmpty ? "Denied \(title)" : "Denied \(title): \(reason)")
    }

    private func answer(_ answer: PermissionAnswer, _ summary: String) {
        let buttons = [allowButton, allowAlwaysButton, denyButton]
        for button in buttons { button.isEnabled = false }
        if onAnswer?(answer, summary) != true {
            for button in buttons { button.isEnabled = true }
        }
    }
}

/// What one of Claude Code's `permission_suggestions` does, in one line.
enum PermissionSuggestionText {
    static func describe(_ suggestion: JSONValue) -> String {
        let place = destination(suggestion["destination"]?.stringValue)
        switch suggestion["type"]?.stringValue {
        case "addRules", "replaceRules":
            let verb = switch suggestion["behavior"]?.stringValue {
            case "deny": "Always deny"
            case "ask": "Always ask before"
            default: "Always allow"
            }
            return "\(verb) \(rules(suggestion)) \(place)"
        case "removeRules":
            return "Remove the rules \(rules(suggestion)) \(place)"
        case "setMode":
            let mode = suggestion["mode"]?.stringValue ?? ""
            let what = switch mode {
            case "acceptEdits": "Accept edits"
            case "default": "Ask before each action"
            case "plan": "Plan only"
            default: "Switch to the \(mode) mode"
            }
            return "\(what) \(place)"
        case "addDirectories":
            return "Allow access to \(directories(suggestion)) \(place)"
        case "removeDirectories":
            return "Remove access to \(directories(suggestion)) \(place)"
        case let type:
            return "Change permissions (\(type ?? "unknown")) \(place)"
        }
    }

    private static func destination(_ value: String?) -> String {
        switch value {
        case "session", "cliArg": "for the rest of this session"
        case "localSettings": "in this project (writes .claude/settings.local.json)"
        case "projectSettings": "in this project (writes .claude/settings.json)"
        case "userSettings": "in all projects (writes ~/.claude/settings.json)"
        case let other: "(\(other ?? "unknown destination"))"
        }
    }

    private static func rules(_ suggestion: JSONValue) -> String {
        (suggestion["rules"]?.arrayValue ?? []).map { rule in
            let tool = rule["toolName"]?.stringValue ?? "?"
            let content = rule["ruleContent"]?.stringValue
            return "`" + (content.map { "\(tool)(\($0))" } ?? tool) + "`"
        }.joined(separator: ", ")
    }

    private static func directories(_ suggestion: JSONValue) -> String {
        (suggestion["directories"]?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: ", ")
    }
}
