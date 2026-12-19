import AppKit
import Testing
@testable import VibeDiffCore
@testable import VibeDiff

/// A check box or radio button changes its state when the mouse clicks it; `sendAction` alone does not.
@MainActor
private func choose(_ button: NSButton) {
    button.state = button.state == .on ? .off : .on
    click(button)
}

/// Typing in a field posts this notification; setting `stringValue` does not.
@MainActor
private func type(_ text: String, into field: NSTextField) {
    field.stringValue = text
    NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
}

private func option(_ label: String) -> JSONValue {
    .object(["label": .string(label), "description": .string(label + " option")])
}

private let twoQuestions = PermissionRequest(
    requestID: "q", toolName: "AskUserQuestion", displayName: "AskUserQuestion",
    input: .object(["questions": .array([
        .object(["question": .string("Which color?"), "header": .string("Color"), "multiSelect": .bool(false), "options": .array([option("Red"), option("Blue")])]),
        .object(["question": .string("Which sizes?"), "header": .string("Size"), "multiSelect": .bool(true), "options": .array([option("S"), option("M"), option("L")])]),
    ])]),
    description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)

@Suite(.serialized) @MainActor
struct ChatCardTests {
    @Test func singleQuestionAnswersOnOneClick() async throws {
        let probe = try ChatProbe("09_ask_user_question")
        defer { probe.tearDown() }
        probe.send("[[ASK]] Ask me a question")
        let card = try #require(await probe.open(QuestionCardView.self, "Question: Which color?"))
        #expect(card.answersOnOneClick)
        #expect(card.optionButtons.flatMap { $0 }.map(\.title) == ["Red", "Blue"])
        #expect(!card.submitButton.isEnabled)

        click(card.optionButtons[0][1])
        #expect(await waitUntil { probe.answers.count == 1 })
        #expect(probe.received.last == probe.relocated(6))
        #expect(await waitUntil { probe.text.contains("Answered \"Which color?\": Blue") })
        #expect(await waitUntil { probe.text.contains("Done.") })
        #expect(probe.card == nil)
    }

    @Test func severalQuestionsNeedSubmit() async throws {
        var sent: [PermissionAnswer] = []
        func answers() -> JSONValue? {
            guard case .allow(let input, nil)? = sent.last else { return nil }
            #expect(input["questions"] == twoQuestions.input["questions"])
            return input["answers"]
        }

        let card = QuestionCardView(request: twoQuestions, title: "2 questions: Which color? …")
        card.onAnswer = { answer, _ in
            sent.append(answer)
            return true
        }
        #expect(!card.answersOnOneClick)
        #expect(card.optionButtons.map { $0.map(\.title) } == [["Red", "Blue"], ["S", "M", "L"]])
        #expect(!card.submitButton.isEnabled)
        choose(card.optionButtons[0][0])
        #expect(sent.isEmpty && !card.submitButton.isEnabled)
        choose(card.optionButtons[0][1])
        #expect(card.optionButtons[0].map(\.state) == [.off, .on])
        choose(card.optionButtons[1][0])
        choose(card.optionButtons[1][2])
        #expect(card.submitButton.isEnabled)
        click(card.submitButton)
        #expect(answers() == .object(["Which color?": .string("Blue"), "Which sizes?": .string("S, L")]))

        let other = QuestionCardView(request: twoQuestions, title: "2 questions: Which color? …")
        other.onAnswer = { answer, _ in
            sent.append(answer)
            return true
        }
        type("Green", into: other.otherFields[0])
        #expect(!other.submitButton.isEnabled)
        type("XL", into: other.otherFields[1])
        #expect(other.submitButton.isEnabled)
        choose(other.optionButtons[1][1])
        click(other.submitButton)
        #expect(answers() == .object(["Which color?": .string("Green"), "Which sizes?": .string("M, XL")]))
        #expect(!other.submitButton.isEnabled && !other.skipButton.isEnabled)
    }

    @Test func skipDeclines() async throws {
        let probe = try ChatProbe("09_ask_user_question")
        defer { probe.tearDown() }
        probe.send("[[ASK]] Ask me a question")
        let card = try #require(await probe.open(QuestionCardView.self, "Question: Which color?"))
        click(card.skipButton)
        #expect(await waitUntil { probe.answers.count == 1 })
        #expect(probe.answers.last == .object(["behavior": .string("deny"), "message": .string("The user did not answer.")]))
        #expect(await waitUntil { probe.text.contains("Skipped Question: Which color?") })
    }

    @Test func planCardApproves() async throws {
        let probe = try ChatProbe("10_plan_mode_exit_plan")
        defer { probe.tearDown() }
        probe.send("[[PLAN]] Plan creating a.txt")
        let card = try #require(await probe.open(PlanCardView.self, "Plan"))
        let plan = card.planText.attributedStringValue
        #expect(plan.string.contains("Plan\n") && plan.string.contains("Create a.txt"))
        let heading = try #require(plan.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(heading.pointSize == ChatTheme.heading(1).pointSize)
        #expect([card.approveAcceptEditsButton, card.approveButton, card.keepPlanningButton].map(\.title)
            == ["Approve and Accept Edits", "Approve", "Keep Planning"])

        click(card.approveAcceptEditsButton)
        #expect(await waitUntil { probe.answers.count == 1 })
        #expect(probe.received.last == probe.relocated(23))
        #expect(await waitUntil { probe.chat.session.permissionMode == .acceptEdits })
        #expect(await waitUntil { probe.text.contains("Approved the plan, accepting edits") })
    }

    @Test func planCardKeepsPlanning() async throws {
        let probe = try ChatProbe("10_plan_mode_exit_plan")
        defer { probe.tearDown() }
        probe.send("[[PLAN]] Plan creating a.txt")
        let card = try #require(await probe.open(PlanCardView.self, "Plan"))
        type("smaller steps", into: card.commentField)
        click(card.keepPlanningButton)
        #expect(await waitUntil { probe.answers.count == 1 })
        #expect(probe.answers.last == .object(["behavior": .string("deny"), "message": .string("smaller steps")]))
        #expect(await waitUntil { probe.text.contains("Kept planning: smaller steps") })
    }

    @Test func cardsFollowThePaneWidth() async throws {
        let probe = try ChatProbe("09_ask_user_question")
        defer { probe.tearDown() }
        let controller = probe.controller!
        controller.window?.setContentSize(NSSize(width: 1300, height: 900))
        probe.send("[[ASK]] Ask me a question")
        let card = try #require(await probe.open(QuestionCardView.self, "Question: Which color?"))
        type("Green", into: card.otherFields[0])
        // Enough below the card to scroll it out of view, where TextKit does not lay it out again.
        let plan = String(repeating: "- a step of the plan\n", count: 80)
        probe.chat.session.receive(.permissionRequest(PermissionRequest(
            requestID: "p", toolName: "ExitPlanMode", displayName: "ExitPlanMode", input: .object(["plan": .string(plan)]),
            description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)))
        probe.chat.frameTick()
        probe.chat.textView.scrollToEndOfDocument(nil)
        controller.window?.displayIfNeeded()
        let split = controller.split.splitView
        for room in [500.0, 330.0] {
            split.setPosition(split.bounds.width - room, ofDividerAt: 1)
            controller.window?.layoutIfNeeded()
            probe.chat.frameTick()
            // As at the end of a frame: following the end, TextKit sizes the view to the text near the end until it draws.
            controller.window?.displayIfNeeded()
            probe.chat.textView.scroll(.zero)
            controller.window?.displayIfNeeded()
            let container = try #require(probe.chat.textView.textContainer).size.width
            let storage = try #require(probe.chat.textView.textStorage)
            var cards: [ChatCardView] = []
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let card = (value as? ChatCardAttachment)?.card { cards.append(card) }
            }
            #expect(cards.count == 2)
            let question = try #require(cards.first as? QuestionCardView)
            #expect(question.frame.width <= container && question.frame.width > container - 30)
            #expect(question.otherFields[0].stringValue == "Green")
        }
    }

    @Test func allowAlwaysNeverSetsAModeThatSkipsQuestions() {
        func card(_ suggestions: [JSONValue]) -> PermissionCardView {
            PermissionCardView(request: PermissionRequest(
                requestID: "r", toolName: "Write", displayName: "Write", input: .object(["file_path": .string("a.txt")]),
                description: nil, suggestions: suggestions, blockedPath: nil, toolUseID: nil), title: "Write a.txt")
        }
        func setMode(_ mode: String) -> JSONValue {
            .object(["type": .string("setMode"), "mode": .string(mode), "destination": .string("session")])
        }
        let rule = JSONValue.object(["type": .string("addRules"), "behavior": .string("allow"), "destination": .string("localSettings"),
                                     "rules": .array([.object(["toolName": .string("Write")])])])
        for mode in ["auto", "bypassPermissions", "dontAsk"] {
            #expect(card([rule, setMode(mode)]).allowAlwaysButton.isHidden, "\(mode)")
        }
        for mode in ["acceptEdits", "default", "plan"] {
            #expect(!card([setMode(mode)]).allowAlwaysButton.isHidden, "\(mode)")
        }
        #expect(!card([rule]).allowAlwaysButton.isHidden)
        #expect(card([]).allowAlwaysButton.isHidden)
    }

    /// A card typed in, then rendered again for a narrower pane; returns the card before and after.
    private func rebuildWhileTyping(_ probe: ChatProbe) async throws -> (old: QuestionCardView, new: QuestionCardView) {
        let controller = probe.controller!
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1300, height: 900))
        probe.send("[[ASK]] Ask me a question")
        let card = try #require(await probe.open(QuestionCardView.self, "Question: Which color?"))
        type("Green tea", into: card.otherFields[0])
        // The card is in the text before TextKit puts its view in the window; only then can a person click into it.
        #expect(await waitUntil(5) { card.otherFields[0].window === window })
        #expect(window.makeFirstResponder(card.otherFields[0]))
        #expect((window.firstResponder as? NSText)?.delegate === card.otherFields[0])
        card.otherFields[0].currentEditor()?.selectedRange = NSRange(location: 2, length: 3)

        let split = controller.split.splitView
        split.setPosition(split.bounds.width - 400, ofDividerAt: 1)
        window.layoutIfNeeded()
        probe.chat.frameTick()
        let rebuilt = try #require(probe.card as? QuestionCardView)
        #expect(rebuilt !== card)
        #expect(rebuilt.otherFields[0].stringValue == "Green tea")
        return (card, rebuilt)
    }

    @Test func aFieldKeepsTheKeyboardWhenItsCardIsRebuilt() async throws {
        let probe = try ChatProbe("09_ask_user_question")
        defer { probe.tearDown() }
        probe.chat.windowIsKey = { _ in true }
        probe.chat.keyboardPatience = .seconds(120)
        let window = try #require(probe.controller.window)
        let (_, rebuilt) = try await rebuildWhileTyping(probe)
        #expect(await waitUntil(5) { (window.firstResponder as? NSText)?.delegate === rebuilt.otherFields[0] })
        let editor = try #require(window.firstResponder as? NSText)
        #expect(editor.selectedRange == NSRange(location: 2, length: 3))

        // A later layout takes the card out of the window and puts it back.
        editor.selectedRange = NSRange(location: 4, length: 0)
        await pump(0.1)
        let parent = try #require(rebuilt.superview)
        rebuilt.removeFromSuperview()
        #expect(!(window.firstResponder is NSText))
        parent.addSubview(rebuilt)
        #expect(await waitUntil(5) { (window.firstResponder as? NSText)?.delegate === rebuilt.otherFields[0] })
        #expect((window.firstResponder as? NSText)?.selectedRange == NSRange(location: 4, length: 0))
    }

    @Test func theKeyboardStaysWhereThePersonMovedIt() async throws {
        let probe = try ChatProbe("09_ask_user_question")
        defer { probe.tearDown() }
        probe.chat.windowIsKey = { _ in true }
        let window = try #require(probe.controller.window)
        let (_, rebuilt) = try await rebuildWhileTyping(probe)
        // Before TextKit puts the new card in the window.
        #expect(rebuilt.otherFields[0].window == nil)
        probe.chat.focus()
        #expect(await waitUntil(5) { rebuilt.otherFields[0].window != nil })
        await pump(1.2)
        #expect(window.firstResponder === probe.chat.input.textView)
    }

    @Test func noKeyboardMoveInAWindowThatIsNotKey() async throws {
        let probe = try ChatProbe("09_ask_user_question")
        defer { probe.tearDown() }
        let window = try #require(probe.controller.window)
        let (_, rebuilt) = try await rebuildWhileTyping(probe)
        #expect(await waitUntil(5) { rebuilt.otherFields[0].window != nil })
        await pump(0.3)
        #expect((window.firstResponder as? NSText)?.delegate !== rebuilt.otherFields[0])
    }

    @Test func renderingAgainKeepsWhatWasTyped() {
        let renderer = ChatRenderer(root: URL(fileURLWithPath: "/tmp/project", isDirectory: true))
        func card<Card: ChatCardView>(_ request: PermissionRequest, as type: Card.Type) -> Card? {
            let text = renderer.render(ChatItem(id: 1, content: .card(request, .open), isExpanded: false))
            return (text.attribute(.attachment, at: 0, effectiveRange: nil) as? ChatCardAttachment)?.card as? Card
        }

        let first = card(twoQuestions, as: QuestionCardView.self)
        type("Green", into: first!.otherFields[0])
        choose(first!.optionButtons[1][1])
        let second = card(twoQuestions, as: QuestionCardView.self)
        #expect(second !== first)
        #expect(second?.otherFields[0].stringValue == "Green")
        #expect(second?.optionButtons[1].map(\.state) == [.off, .on, .off])

        let plan = PermissionRequest(requestID: "p", toolName: "ExitPlanMode", displayName: "ExitPlanMode",
                                     input: .object(["plan": .string("# Plan\n1. Step\n")]), description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)
        type("smaller steps", into: card(plan, as: PlanCardView.self)!.commentField)
        #expect(card(plan, as: PlanCardView.self)?.commentField.stringValue == "smaller steps")

        let bash = PermissionRequest(requestID: "b", toolName: "Bash", displayName: "Bash", input: .object(["command": .string("ls")]),
                                     description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)
        type("use b", into: card(bash, as: PermissionCardView.self)!.reasonField)
        #expect(card(bash, as: PermissionCardView.self)?.reasonField.stringValue == "use b")

        // Once closed, nothing typed is kept.
        _ = renderer.render(ChatItem(id: 1, content: .card(bash, .answered("Allowed Bash: ls")), isExpanded: false))
        #expect(card(bash, as: PermissionCardView.self)?.reasonField.stringValue == "")
    }

    @Test func aWithdrawnCardKeepsNothingTyped() {
        let renderer = ChatRenderer(root: URL(fileURLWithPath: "/tmp/project", isDirectory: true))
        func card(_ request: PermissionRequest) -> PermissionCardView? {
            let text = renderer.render(ChatItem(id: 1, content: .card(request, .open), isExpanded: false))
            return (text.attribute(.attachment, at: 0, effectiveRange: nil) as? ChatCardAttachment)?.card as? PermissionCardView
        }
        func bash(_ id: String) -> PermissionRequest {
            PermissionRequest(requestID: id, toolName: "Bash", displayName: "Bash", input: .object(["command": .string("ls")]),
                              description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)
        }
        type("still open", into: card(bash("a"))!.reasonField)
        type("withdrawn", into: card(bash("b"))!.reasonField)
        renderer.forgetDrafts(exceptFor: ["a"])
        #expect(card(bash("a"))?.reasonField.stringValue == "still open")
        #expect(card(bash("b"))?.reasonField.stringValue == "")
    }

    @Test func aQuestionWithoutQuestionsIsAPermissionCard() {
        let renderer = ChatRenderer(root: URL(fileURLWithPath: "/tmp/project", isDirectory: true))
        let odd = PermissionRequest(requestID: "o", toolName: "AskUserQuestion", displayName: "AskUserQuestion",
                                    input: .object(["questions": .array([])]), description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)
        let text = renderer.render(ChatItem(id: 1, content: .card(odd, .open), isExpanded: false))
        #expect((text.attribute(.attachment, at: 0, effectiveRange: nil) as? ChatCardAttachment)?.card is PermissionCardView)
    }
}
