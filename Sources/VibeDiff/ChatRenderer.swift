import AppKit
import VibeDiffCore

/// Turns one chat item into the text that stands for it in the conversation; every result ends with "\n".
/// Keeps tool titles once computed: making one resolves paths on disk.
final class ChatRenderer {
    let root: URL
    /// The text container's width; a user bubble is pushed to its right edge.
    var width: CGFloat = 0
    /// For tables; before the first layout they are as wide as their text.
    var textWidth: CGFloat { width > 0 ? width : .greatestFiniteMagnitude }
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
            // Pictures alone have only their names below.
            if !message.isEmpty || item.context.isEmpty { text.append(bubble(message)) }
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
                text.append(ChatMarkdown.render(markdown, streaming: streaming, width: textWidth))
            }
        case .thinking(let thought, _):
            text.append(line("Thinking", font: ChatTheme.small, color: ChatTheme.secondaryText, style: ChatStyle.paragraph(before: 8),
                             toggle: item))
            if item.isExpanded {
                text.append(line(thought, font: ChatTheme.small, color: ChatTheme.secondaryText, style: ChatStyle.paragraph(before: 2, indent: 16)))
            }
        case .tools(let calls):
            text.append(tools(calls, item: item, indent: 0))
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
        stream.width = textWidth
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
        stream.width = textWidth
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
        if let toggle { result.append(arrow(.toggle(itemID: toggle.id), isOpen: toggle.isExpanded, font: font)) }
        result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
        ChatStyle.keepSpaceOnFirstParagraph(result)
        return result
    }

    private func arrow(_ link: ChatLink, isOpen: Bool, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: isOpen ? "  \u{25BE}" : "  \u{203A}", attributes: [
            .font: font, .foregroundColor: ChatTheme.secondaryText, .link: ChatLink.url(link),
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
            let style = ChatStyle.paragraph(before: index == 0 ? 22 : 0, indent: indent)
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
        let made = ToolSummary.line(call, root: root)
        summaries[call.id] = made
        return made
    }

    /// What was done is quiet, so that what it was done to stands out.
    private static func styled(_ title: String) -> NSMutableAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [.font: ChatTheme.small, .foregroundColor: ChatTheme.secondaryText])
        let verb = (title as NSString).rangeOfCharacter(from: CharacterSet(charactersIn: " :"))
        if verb.location != NSNotFound { text.addAttribute(.foregroundColor, value: ChatTheme.text, range: NSRange(location: verb.location + 1, length: text.length - verb.location - 1)) }
        return text
    }

    private func title(_ call: ToolCall) -> NSAttributedString {
        let made = summary(call), text = Self.styled(made.title)
        if call.name == "Bash", made.title.hasPrefix("Bash: ") {
            text.addAttribute(.font, value: ChatTheme.code(11.5), range: NSRange(location: 6, length: text.length - 6))
        } else if let path = made.filePath, made.title.hasSuffix(path) {
            let range = NSRange(location: text.length - (path as NSString).length, length: (path as NSString).length)
            text.addAttributes([.link: ChatLink.url(.openFile(path: path)), .foregroundColor: ChatTheme.link], range: range)
        }
        return text
    }

    /// One call opens to its input and result, a group to a line for each call, which opens in turn.
    private func tools(_ calls: [ToolCall], item: ChatItem, indent: CGFloat) -> NSAttributedString {
        guard let first = calls.first else { return NSAttributedString() }
        let open = ChatLink.toggle(itemID: item.id), text = NSMutableAttributedString()
        guard calls.count > 1 else {
            text.append(toolLine(title(first), first.status, open, isOpen: item.isExpanded, indent: indent))
            if item.isExpanded { text.append(toolDetails(first, indent: indent + 16)) }
            return text
        }
        let whole = NSMutableAttributedString(attributedString: Self.styled(ToolSummary.group(calls, root: root)))
        let running = calls.last { $0.status == .running }, failed = calls.count { $0.status == .failed }
        if let running {
            whole.append(NSAttributedString(string: "  \u{00B7}  \(summary(running).title)", attributes: [.font: ChatTheme.small, .foregroundColor: ChatTheme.secondaryText]))
        } else if failed > 0, failed < calls.count {
            whole.append(NSAttributedString(string: "  \u{00B7}  \(failed) failed", attributes: [.font: ChatTheme.small, .foregroundColor: ChatTheme.error]))
        }
        let status: ToolStatus = running != nil ? .running : failed == calls.count ? .failed : calls.allSatisfy { $0.status == .denied } ? .denied : .succeeded
        text.append(toolLine(whole, status, open, isOpen: item.isExpanded, indent: indent))
        guard item.isExpanded else { return text }
        for call in calls {
            text.append(toolLine(title(call), call.status, .toggleCall(id: call.id), isOpen: call.isExpanded, indent: indent + 16))
            if call.isExpanded { text.append(toolDetails(call, indent: indent + 32)) }
        }
        return text
    }

    private func toolLine(_ title: NSAttributedString, _ status: ToolStatus, _ link: ChatLink, isOpen: Bool, indent: CGFloat) -> NSAttributedString {
        let (symbol, color): (String, NSColor) = switch status {
        case .running: ("\u{25CB}", ChatTheme.secondaryText)
        case .succeeded: ("\u{2713}", ChatTheme.succeeded)
        case .failed: ("\u{2715}", ChatTheme.error)
        case .denied: ("\u{2298}", ChatTheme.secondaryText)
        }
        let style = ChatStyle.paragraph(before: indent > 0 ? 3 : 6, indent: indent)
        let text = NSMutableAttributedString(string: symbol + " ", attributes: [.font: ChatTheme.small, .foregroundColor: color])
        text.append(title)
        text.append(arrow(link, isOpen: isOpen, font: ChatTheme.small))
        // The whole line opens, but for the name of a file, which goes to the file.
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value == nil { text.addAttribute(.link, value: ChatLink.url(link), range: range) }
        }
        text.append(NSAttributedString(string: "\n", attributes: [.font: ChatTheme.small]))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    private func toolDetails(_ call: ToolCall, indent: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if let input = input(of: call) { text.append(ChatCode.box(input, before: 6, inset: indent)) }
        for child in call.children { text.append(nested(child, indent: indent + 16)) }
        // Of an edit that worked it only says so.
        if let result = call.result, !result.isEmpty, call.status != .succeeded || !["Edit", "MultiEdit", "Write"].contains(call.name) {
            text.append(ChatCode.box(NSMutableAttributedString(string: result.hasSuffix("\n") ? String(result.dropLast()) : result, attributes: [.font: Self.detailFont, .foregroundColor: ChatTheme.secondaryText]), before: 6, inset: indent))
        }
        return text
    }

    /// A subagent's own message inside an expanded Agent line.
    private func nested(_ item: ChatItem, indent: CGFloat) -> NSAttributedString {
        switch item.content {
        case .tools(let calls): tools(calls, item: item, indent: indent)
        case .text(let message, _): line(message, font: ChatTheme.small, color: ChatTheme.text, style: ChatStyle.paragraph(before: 2, indent: indent))
        default: NSAttributedString()
        }
    }

    private static var detailFont: NSFont { ChatTheme.code(11.5) }

    /// With colors: a command, what an edit took out and put in, a new file; else indented JSON.
    private func input(of call: ToolCall) -> NSMutableAttributedString? {
        func plain(_ text: String) -> NSMutableAttributedString { NSMutableAttributedString(string: text, attributes: [.font: Self.detailFont, .foregroundColor: ChatTheme.text]) }
        if ["Edit", "MultiEdit"].contains(call.name) {
            let edits = (call.input["edits"]?.arrayValue ?? [call.input]).compactMap { edit in edit["old_string"]?.stringValue.map { ($0, edit["new_string"]?.stringValue ?? "") } }
            if !edits.isEmpty {
                let text = plain(edits.map(Self.change).joined(separator: "\n@@\n"))
                ChatCode.color(text, hint: "diff")
                return text
            }
        }
        if call.name == "Write", let content = call.input["content"]?.stringValue, !content.isEmpty {
            let text = plain(content.hasSuffix("\n") ? String(content.dropLast()) : content)
            if content.utf8.count <= ChatCode.colorLimit { ChatCode.color(text, path: call.input["file_path"]?.stringValue ?? "") }
            return text
        }
        let shown = Self.inputText(name: call.name, input: call.input)
        guard !shown.isEmpty else { return nil }
        let text = plain(shown)
        if shown.utf8.count <= ChatCode.colorLimit { ChatCode.color(text, hint: call.name == "Bash" ? "sh" : "json") }
        return text
    }

    /// Lines that are the same at both ends stay plain.
    private static func change(_ old: String, _ new: String) -> String {
        var removed = old.isEmpty ? [] : old.components(separatedBy: "\n"), added = new.isEmpty ? [] : new.components(separatedBy: "\n")
        let start = zip(removed, added).prefix { $0 == $1 }.map(\.0)
        (removed, added) = (Array(removed.dropFirst(start.count)), Array(added.dropFirst(start.count)))
        let end = Array(zip(removed.reversed(), added.reversed()).prefix { $0 == $1 }.map(\.0).reversed())
        return (start.map { "  " + $0 } + removed.dropLast(end.count).map { "- " + $0 } + added.dropLast(end.count).map { "+ " + $0 } + end.map { "  " + $0 }).joined(separator: "\n")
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
