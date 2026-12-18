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

/// A permission question: what the tool wants to do, and Allow, Allow Always and Deny.
final class PermissionCardView: ChatCardView {
    let allowButton = NSButton(title: "Allow", target: nil, action: nil)
    let allowAlwaysButton = NSButton(title: "Allow Always", target: nil, action: nil)
    let denyButton = NSButton(title: "Deny", target: nil, action: nil)
    let reasonField = NSTextField()
    /// What Allow Always does, one line per suggestion; empty when the button is hidden.
    let alwaysText: String

    override init(request: PermissionRequest, title: String, draft: CardDraft = CardDraft()) {
        let offersAlways = !request.suggestions.isEmpty
            && !request.suggestions.contains { $0["mode"]?.stringValue == "bypassPermissions" }
        alwaysText = offersAlways ? request.suggestions.map(PermissionSuggestionText.describe).joined(separator: "\n") : ""
        super.init(request: request, title: title, draft: draft)
        build(offersAlways: offersAlways)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var answerControls: [NSControl] { [allowButton, allowAlwaysButton, denyButton] }

    private func build(offersAlways: Bool) {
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
        addField(reasonField, placeholder: "Reason for denying (optional)", text: draft.text) { [draft] in draft.text = $0 }

        for button in [allowButton, allowAlwaysButton, denyButton] {
            button.bezelStyle = .push
            button.controlSize = .regular
            button.target = self
        }
        allowButton.action = #selector(allow(_:))
        allowAlwaysButton.action = #selector(allowAlways(_:))
        denyButton.action = #selector(deny(_:))
        allowAlwaysButton.isHidden = !offersAlways
        stack.addArrangedSubview(row([allowButton, allowAlwaysButton, denyButton]))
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
}

/// AskUserQuestion: each question with its options, and an "Other" field. One single-choice question is answered
/// by one click; otherwise Submit sends every answer once each question has one.
final class QuestionCardView: ChatCardView {
    let questions: [AskedQuestion]
    /// Per question, in the order of its options: push buttons, radio buttons, or check boxes for `multiSelect`.
    private(set) var optionButtons: [[NSButton]] = []
    private(set) var otherFields: [NSTextField] = []
    let submitButton = NSButton(title: "Submit", target: nil, action: nil)
    let skipButton = NSButton(title: "Skip", target: nil, action: nil)

    var answersOnOneClick: Bool { questions.count == 1 && !questions[0].multiSelect }

    override init(request: PermissionRequest, title: String, draft: CardDraft = CardDraft()) {
        questions = QuestionAnswers.questions(request)
        super.init(request: request, title: title, draft: draft)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var answerControls: [NSControl] { optionButtons.flatMap { $0 } + otherFields + [submitButton, skipButton] }

    override func enableAnswerControls() {
        super.enableAnswerControls()
        updateSubmit()
    }

    private func build() {
        for (index, question) in questions.enumerated() {
            if !question.header.isEmpty {
                add(label(question.header, font: ChatTheme.smallBold, color: ChatTheme.secondaryText))
            }
            add(label(question.question, font: ChatTheme.title, color: ChatTheme.text))
            let chosen = draft.chosen[index] ?? []
            var buttons: [NSButton] = []
            for (offset, option) in question.options.enumerated() {
                let button: NSButton
                if answersOnOneClick {
                    button = push(option.label, #selector(optionChosen(_:)))
                } else if question.multiSelect {
                    button = NSButton(checkboxWithTitle: option.label, target: self, action: #selector(optionChosen(_:)))
                } else {
                    button = NSButton(radioButtonWithTitle: option.label, target: self, action: #selector(optionChosen(_:)))
                }
                button.tag = index * 1_000 + offset
                button.state = chosen.contains(option.label) ? .on : .off
                button.toolTip = option.description.isEmpty ? nil : option.description
                buttons.append(button)
                let description = NSTextField(labelWithString: option.description)
                description.font = ChatTheme.small
                description.textColor = ChatTheme.secondaryText
                description.lineBreakMode = .byTruncatingTail
                description.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                add(row([button, description]))
            }
            optionButtons.append(buttons)
            let field = NSTextField()
            otherFields.append(field)
            addField(field, placeholder: "Other", text: draft.other[index] ?? "") { [weak self] text in
                self?.draft.other[index] = text
                self?.updateSubmit()
            }
        }
        for (button, action) in [(submitButton, #selector(submit(_:))), (skipButton, #selector(skip(_:)))] {
            button.bezelStyle = .push
            button.target = self
            button.action = action
        }
        stack.addArrangedSubview(row([submitButton, skipButton]))
        updateSubmit()
    }

    /// Chosen labels in the order of the options, then the "Other" text; a single choice is replaced by "Other".
    private func values(_ index: Int) -> [String] {
        let question = questions[index]
        let chosen = draft.chosen[index] ?? []
        let labels = question.options.map(\.label).filter(chosen.contains)
        let other = otherFields[index].stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if other.isEmpty { return labels }
        return question.multiSelect ? labels + [other] : [other]
    }

    private func updateSubmit() {
        submitButton.isEnabled = questions.indices.allSatisfy { !values($0).isEmpty }
    }

    @objc private func optionChosen(_ sender: NSButton) {
        let index = sender.tag / 1_000, offset = sender.tag % 1_000
        guard questions.indices.contains(index), questions[index].options.indices.contains(offset) else { return }
        let label = questions[index].options[offset].label
        if answersOnOneClick {
            return send([questions[index].question: [label]])
        }
        if questions[index].multiSelect {
            if sender.state == .on { draft.chosen[index, default: []].insert(label) } else { draft.chosen[index]?.remove(label) }
        } else {
            // The buttons sit in separate rows, so AppKit does not group them.
            for button in optionButtons[index] { button.state = button === sender ? .on : .off }
            draft.chosen[index] = [label]
        }
        updateSubmit()
    }

    @objc private func submit(_ sender: Any?) {
        var choices: [String: [String]] = [:]
        for index in questions.indices { choices[questions[index].question] = values(index) }
        send(choices)
    }

    private func send(_ choices: [String: [String]]) {
        let shown = questions.compactMap { question in
            choices[question.question].map { "\"\(question.question)\": \($0.joined(separator: ", "))" }
        }
        answer(QuestionAnswers.answer(request, choices: choices), "Answered " + shown.joined(separator: "; "))
    }

    @objc private func skip(_ sender: Any?) {
        answer(.deny(message: "The user did not answer."), "Skipped \(title)")
    }
}

/// ExitPlanMode: the plan as markdown, then approve with a mode for the rest of the session, or keep planning.
final class PlanCardView: ChatCardView {
    let planText: NSTextField
    let approveAcceptEditsButton = NSButton(title: "Approve and Accept Edits", target: nil, action: nil)
    let approveButton = NSButton(title: "Approve", target: nil, action: nil)
    let keepPlanningButton = NSButton(title: "Keep Planning", target: nil, action: nil)
    let commentField = NSTextField()

    init(request: PermissionRequest, title: String, plan: NSAttributedString, draft: CardDraft = CardDraft()) {
        planText = NSTextField(wrappingLabelWithString: "")
        super.init(request: request, title: title, draft: draft)
        add(label(title, font: ChatTheme.title, color: ChatTheme.text))
        // The renderer ends every block with a newline, which a label shows as an empty line.
        let trimmed = NSMutableAttributedString(attributedString: plan)
        while trimmed.string.hasSuffix("\n") { trimmed.deleteCharacters(in: NSRange(location: trimmed.length - 1, length: 1)) }
        planText.attributedStringValue = trimmed
        planText.isSelectable = true
        planText.allowsEditingTextAttributes = true
        add(planText)
        stack.setCustomSpacing(12, after: planText)
        for (button, action) in [(approveAcceptEditsButton, #selector(approveAcceptingEdits(_:))), (approveButton, #selector(approve(_:))),
                                 (keepPlanningButton, #selector(keepPlanning(_:)))] {
            button.bezelStyle = .push
            button.target = self
            button.action = action
        }
        stack.addArrangedSubview(row([approveAcceptEditsButton, approveButton]))
        addField(commentField, placeholder: "What to change (optional)", text: draft.text) { [draft] in draft.text = $0 }
        stack.addArrangedSubview(keepPlanningButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var answerControls: [NSControl] { [approveAcceptEditsButton, approveButton, keepPlanningButton] }

    override func height(forWidth width: CGFloat) -> CGFloat {
        planText.preferredMaxLayoutWidth = width - 2 * Self.inset
        return super.height(forWidth: width)
    }

    private func approval(_ mode: PermissionMode) -> PermissionAnswer {
        .allow(input: request.input, permissions: [
            .object(["type": .string("setMode"), "mode": .string(mode.rawValue), "destination": .string("session")]),
        ])
    }

    @objc private func approveAcceptingEdits(_ sender: Any?) {
        answer(approval(.acceptEdits), "Approved the plan, accepting edits")
    }

    @objc private func approve(_ sender: Any?) {
        answer(approval(.ask), "Approved the plan")
    }

    @objc private func keepPlanning(_ sender: Any?) {
        let comment = commentField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        answer(.deny(message: comment.isEmpty ? "The user wants to keep planning." : comment),
               comment.isEmpty ? "Kept planning" : "Kept planning: \(comment)")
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
