import AppKit
import VibeDiffCore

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
