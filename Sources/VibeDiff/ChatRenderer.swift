import AppKit
import VibeDiffCore

/// Turns one chat item into the text that stands for it in the conversation; every result ends with "\n".
/// Keeps tool titles once computed: making one resolves paths on disk.
final class ChatRenderer {
    let root: URL
    /// The text container's width; a user bubble is pushed to its right edge.
    var width: CGFloat = 0
    private var summaries: [String: ToolSummary] = [:]
    /// Answers being streamed, by item id; dropped when the answer is complete.
    private var streams: [Int: ChatMarkdownStream] = [:]
    /// A streamed answer has a newer rendering than the one handed out: render that item again.
    var onReady: ((Int) -> Void)?
    /// Told how long each block that takes in a background result of a stream ran on the main thread; for tests.
    var onMainThreadBlock: ((Duration) -> Void)?
    /// What was typed in each open card, by request id.
    private var drafts: [String: CardDraft] = [:]

    init(root: URL) {
        self.root = root
    }

    func render(_ item: ChatItem) -> NSAttributedString {
        let text = NSMutableAttributedString()
        switch item.content {
        case .user(let message, let queued):
            text.append(bubble(message))
            text.append(contextLabel(item))
            if queued { text.append(bubbleLabel("Queued")) }
        case .notSent(let message):
            text.append(bubble(message))
            text.append(contextLabel(item))
            text.append(bubbleLabel("Not sent"))
        case .text(let markdown, let streaming):
            if let streamed = streamed(item.id, markdown, streaming: streaming) {
                text.append(streamed)
            } else {
                text.append(ChatMarkdown.render(markdown, streaming: streaming))
            }
        case .thinking(let thought, _):
            text.append(line("Thinking", font: ChatTheme.small, color: ChatTheme.secondaryText, style: ChatStyle.paragraph(before: 8),
                             toggle: item))
            if item.isExpanded {
                text.append(line(thought, font: ChatTheme.small, color: ChatTheme.secondaryText, style: ChatStyle.paragraph(before: 2, indent: 16)))
            }
        case .tools(let calls):
            text.append(toolLine(calls, item: item, indent: 0))
            if item.isExpanded { text.append(toolDetails(calls, indent: 16)) }
        case .card(let request, let state):
            text.append(card(request, state))
        case .note(.unreadable, let lines):
            text.append(line("Claude Code printed output the app could not read", font: ChatTheme.small, color: ChatTheme.secondaryText,
                             style: ChatStyle.paragraph(before: 6), toggle: item))
            if item.isExpanded {
                text.append(line(lines, font: ChatTheme.code(ChatTheme.smallSize), color: ChatTheme.secondaryText,
                                 style: ChatStyle.paragraph(before: 2, indent: 16)))
            }
        case .note(_, let message):
            text.append(line(message, font: ChatTheme.small, color: ChatTheme.secondaryText, style: ChatStyle.paragraph(before: 6)))
        case .error(let kind, let message):
            let shown = NSMutableAttributedString(attributedString: line(message, color: ChatTheme.error, style: ChatStyle.paragraph(before: 8)))
            if kind == .api {
                shown.insert(NSAttributedString(string: "  Try Again", attributes: [
                    .font: ChatTheme.body, .foregroundColor: ChatTheme.link, .link: ChatLink.url(.tryAgain(itemID: item.id)),
                ]), at: shown.length - 1)
            }
            text.append(shown)
        case .divider(let title):
            let style = ChatStyle.paragraph(before: 12)
            style.alignment = .center
            text.append(line("\u{2014} \(title) \u{2014}", font: ChatTheme.small, color: ChatTheme.secondaryText, style: style))
        case .footer(let durationMs, let cost):
            var parts = [Self.duration(durationMs)]
            if let cost { parts.append(cost < 0.01 ? "< $0.01" : String(format: "$%.2f", cost)) }
            text.append(line(parts.joined(separator: " \u{00B7} "), font: ChatTheme.small, color: ChatTheme.secondaryText,
                             style: ChatStyle.paragraph(before: 6)))
        }
        return text
    }

    enum Update { case unchanged, replace(NSRange, with: NSAttributedString) }

    /// Whether an answer still has changes to hand out.
    func isStreaming(_ id: Int) -> Bool { streams[id] != nil }

    /// For an answer that is streaming or just finished: what changed since its last rendering. nil for any other item,
    /// which is rendered again whole.
    func update(_ item: ChatItem) -> Update? {
        guard case .text(let markdown, let streaming) = item.content, let stream = streams[item.id] else { return nil }
        let edit = stream.render(markdown, streaming: streaming)
        if stream.isDone { streams[item.id] = nil }
        guard let edit else { return .unchanged }
        return .replace(edit.range, with: edit.text)
    }

    /// Rendering a complete answer longer than this takes tens of milliseconds.
    static let backgroundLimit = 16_384

    /// The markdown of a complete answer that is better rendered off the main thread, the same as `render` would.
    func slowMarkdown(_ item: ChatItem) -> String? {
        guard case .text(let markdown, streaming: false) = item.content, streams[item.id] == nil,
              markdown.utf8.count > Self.backgroundLimit else { return nil }
        return markdown
    }

    private func streamed(_ id: Int, _ markdown: String, streaming: Bool) -> NSAttributedString? {
        guard streaming || streams[id] != nil else { return nil }
        let stream = streams[id] ?? {
            let made = ChatMarkdownStream()
            made.onReady = { [weak self] in self?.onReady?(id) }
            made.onMainThreadBlock = { [weak self] in self?.onMainThreadBlock?($0) }
            return made
        }()
        streams[id] = stream
        // The whole item is replaced, so any change is taken in full.
        _ = stream.render(markdown, streaming: streaming)
        let text = stream.current(markdown)
        if stream.isDone { streams[id] = nil }
        return text
    }

    static func duration(_ milliseconds: Int) -> String {
        let seconds = Double(milliseconds) / 1000
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let whole = Int(seconds.rounded())
        return "\(whole / 60) min \(whole % 60) s"
    }

    // MARK: - Pieces

    private func line(_ string: String, font: NSFont = ChatTheme.body, color: NSColor = ChatTheme.text,
                      style: NSParagraphStyle, extra: [NSAttributedString.Key: Any] = [:], toggle: ChatItem? = nil) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        attributes.merge(extra) { $1 }
        let result = NSMutableAttributedString(string: string, attributes: attributes)
        if let toggle { result.append(arrow(for: toggle, font: font)) }
        result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
        ChatStyle.keepSpaceOnFirstParagraph(result)
        return result
    }

    private func arrow(for item: ChatItem, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: item.isExpanded ? "  \u{25BE}" : "  \u{203A}", attributes: [
            .font: font, .foregroundColor: ChatTheme.secondaryText, .link: ChatLink.url(.toggle(itemID: item.id)),
        ])
    }

    // MARK: - User bubble

    private func contextLabel(_ item: ChatItem) -> NSAttributedString {
        item.context.isEmpty ? NSAttributedString() : bubbleLabel(item.context.map(\.title).joined(separator: " \u{00B7} "))
    }

    private func bubbleLabel(_ label: String) -> NSAttributedString {
        let style = ChatStyle.paragraph(before: 2)
        style.alignment = .right
        style.tailIndent = -ChatLayoutFragment.bubblePadding
        return line(label, font: ChatTheme.small, color: ChatTheme.secondaryText, style: style)
    }

    /// Left-aligned text, indented so that the bubble ends at the right edge: the indent follows `width`.
    private func bubble(_ message: String) -> NSAttributedString {
        let font = ChatTheme.body
        let pad = ChatLayoutFragment.bubblePadding
        let paragraphs = message.components(separatedBy: "\n")
        let room = width - 2 * ChatLayoutFragment.linePadding - 40 - 2 * pad
        var widest: CGFloat = 0
        if paragraphs.count <= 200 {
            for part in paragraphs {
                widest = max(widest, ceil(NSAttributedString(string: part, attributes: [.font: font]).size().width) + 1)
            }
        } else {
            widest = .greatestFiniteMagnitude
        }
        let fits = room > 0 && widest < room
        let shown = fits ? widest : max(room, 0)
        let indent = 40 + pad + (fits ? room - widest : 0)
        let text = NSMutableAttributedString()
        for (index, part) in paragraphs.enumerated() {
            let style = ChatStyle.paragraph(before: index == 0 ? 16 : 0, indent: indent)
            style.tailIndent = -pad
            if index == paragraphs.count - 1 { style.paragraphSpacing = pad }
            let decoration = ChatDecoration(fill: .bubble(width: shown), isFirst: index == 0, isLast: index == paragraphs.count - 1)
            text.append(NSAttributedString(string: part + "\n", attributes: [
                .font: font, .foregroundColor: ChatTheme.text, .paragraphStyle: style, .chatDecoration: decoration,
            ]))
        }
        return text
    }

    // MARK: - Tools

    private func summary(_ call: ToolCall) -> ToolSummary {
        if let known = summaries[call.id] { return known }
        let made = ToolSummary.make(name: call.name, input: call.input, root: root)
        summaries[call.id] = made
        return made
    }

    private func title(_ calls: [ToolCall]) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: ChatTheme.small, .foregroundColor: ChatTheme.text]
        guard calls.count == 1, let call = calls.first else {
            return NSAttributedString(string: ToolSummary.group(calls, root: root), attributes: attributes)
        }
        let made = summary(call)
        let text = NSMutableAttributedString(string: made.title, attributes: attributes)
        if let path = made.filePath, made.title.hasSuffix(path) {
            let range = NSRange(location: text.length - (path as NSString).length, length: (path as NSString).length)
            text.addAttributes([.link: ChatLink.url(.openFile(path: path)), .foregroundColor: ChatTheme.link], range: range)
        }
        return text
    }

    private func toolLine(_ calls: [ToolCall], item: ChatItem, indent: CGFloat) -> NSAttributedString {
        let statuses = calls.map(\.status)
        let status: ToolStatus = statuses.contains(.running) ? .running
            : statuses.contains(.failed) ? .failed : statuses.contains(.denied) ? .denied : .succeeded
        let (symbol, color): (String, NSColor) = switch status {
        case .running: ("\u{25CB}", ChatTheme.secondaryText)
        case .succeeded: ("\u{2713}", ChatTheme.succeeded)
        case .failed: ("\u{2715}", ChatTheme.error)
        case .denied: ("\u{2298}", ChatTheme.secondaryText)
        }
        let style = ChatStyle.paragraph(before: indent > 0 ? 2 : 6, indent: indent)
        let text = NSMutableAttributedString(string: symbol + " ", attributes: [.font: ChatTheme.small, .foregroundColor: color])
        text.append(title(calls))
        text.append(arrow(for: item, font: ChatTheme.small))
        text.append(NSAttributedString(string: "\n", attributes: [.font: ChatTheme.small]))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    private func toolDetails(_ calls: [ToolCall], indent: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let style = ChatStyle.paragraph(before: 2, indent: indent)
        for call in calls {
            if calls.count > 1 {
                let heading = NSMutableAttributedString(attributedString: title([call]))
                heading.append(NSAttributedString(string: "\n"))
                heading.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: heading.length))
                text.append(heading)
            }
            let input = Self.inputText(name: call.name, input: call.input)
            if !input.isEmpty { text.append(line(input, font: ChatTheme.code(11), color: ChatTheme.secondaryText, style: style)) }
            for child in call.children { text.append(nested(child, indent: indent + 16)) }
            if let result = call.result, !result.isEmpty {
                text.append(line(result, font: ChatTheme.code(11), color: ChatTheme.text, style: style))
            }
        }
        return text
    }

    /// A subagent's own message inside an expanded Agent line.
    private func nested(_ item: ChatItem, indent: CGFloat) -> NSAttributedString {
        switch item.content {
        case .tools(let calls):
            let text = NSMutableAttributedString(attributedString: toolLine(calls, item: item, indent: indent))
            if item.isExpanded { text.append(toolDetails(calls, indent: indent + 16)) }
            return text
        case .text(let message, _):
            return line(message, font: ChatTheme.small, color: ChatTheme.text, style: ChatStyle.paragraph(before: 2, indent: indent))
        default:
            return NSAttributedString()
        }
    }

    /// The input as an expanded tool line shows it: the command for Bash, otherwise indented JSON.
    static func inputText(name: String, input: JSONValue) -> String {
        if name == "Bash", let command = input["command"]?.stringValue { return command }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(input) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func card(_ request: PermissionRequest, _ state: CardState) -> NSAttributedString {
        let key = "card:" + request.requestID
        let title = summaries[key]?.title ?? {
            let made = ToolSummary.make(name: request.toolName, input: request.input, root: root)
            summaries[key] = made
            return made.title
        }()
        let style = ChatStyle.paragraph(before: 8)
        switch state {
        case .open:
            let draft = drafts[request.requestID] ?? CardDraft()
            drafts[request.requestID] = draft
            let attachment = ChatCardAttachment(card: openCard(request, title: title, draft: draft))
            let text = NSMutableAttributedString(attachment: attachment)
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            text.append(NSAttributedString(string: "\n", attributes: [.font: ChatTheme.body, .paragraphStyle: style]))
            return text
        case .answered(let summary):
            drafts[request.requestID] = nil
            return line(summary, font: ChatTheme.small, color: ChatTheme.secondaryText, style: style)
        case .unanswered:
            drafts[request.requestID] = nil
            return line("Not answered (Claude Code stopped): \(title)", font: ChatTheme.small, color: ChatTheme.secondaryText, style: style)
        }
    }

    /// Drops what was typed in cards that are no longer open, such as one Claude Code withdrew.
    func forgetDrafts(exceptFor openRequests: Set<String>) {
        drafts = drafts.filter { openRequests.contains($0.key) }
    }

    private func openCard(_ request: PermissionRequest, title: String, draft: CardDraft) -> ChatCardView {
        switch request.toolName {
        case "AskUserQuestion" where !QuestionAnswers.questions(request).isEmpty:
            return QuestionCardView(request: request, title: title, draft: draft)
        case "ExitPlanMode":
            let plan = ChatMarkdown.render(request.input["plan"]?.stringValue ?? "", streaming: false)
            return PlanCardView(request: request, title: title, plan: plan, draft: draft)
        default:
            return PermissionCardView(request: request, title: title, draft: draft)
        }
    }
}
