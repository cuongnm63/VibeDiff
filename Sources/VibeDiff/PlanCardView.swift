import AppKit
import VibeDiffCore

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
