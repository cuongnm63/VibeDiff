import AppKit
import VibeDiffCore

/// Turns one chat item into the text that stands for it in the conversation; every result ends with "\n".
struct ChatRenderer {
    let root: URL

    func render(_ item: ChatItem) -> NSAttributedString {
        let text = NSMutableAttributedString()
        switch item.content {
        case .user(let message, let queued):
            text.append(line(message, style: bubbleStyle, extra: [.backgroundColor: ChatTheme.bubble]))
            if queued { text.append(line("Queued", font: ChatTheme.small, color: ChatTheme.secondaryText, style: bubbleStyle)) }
        case .text(let markdown, _):
            text.append(line(markdown, style: paragraph(before: 8)))
        case .thinking(let thought, _):
            text.append(line("Thinking", font: ChatTheme.small, color: ChatTheme.secondaryText, style: paragraph(before: 8),
                             toggle: item))
            if item.isExpanded {
                text.append(line(thought, font: ChatTheme.small, color: ChatTheme.secondaryText, style: paragraph(before: 2, indent: 16)))
            }
        case .tools(let calls):
            text.append(toolLine(calls, item: item))
            if item.isExpanded { text.append(toolDetails(calls)) }
        case .card(let request, let state):
            text.append(card(request, state))
        case .note(_, let message):
            text.append(line(message, font: ChatTheme.small, color: ChatTheme.secondaryText, style: paragraph(before: 6)))
        case .error(_, let message):
            text.append(line(message, color: ChatTheme.error, style: paragraph(before: 8)))
        case .divider(let title):
            let style = paragraph(before: 12)
            style.alignment = .center
            text.append(line("\u{2014} \(title) \u{2014}", font: ChatTheme.small, color: ChatTheme.secondaryText, style: style))
        case .footer(let durationMs, let cost):
            var parts = [Self.duration(durationMs)]
            if let cost { parts.append(cost < 0.01 ? "< $0.01" : String(format: "$%.2f", cost)) }
            text.append(line(parts.joined(separator: " \u{00B7} "), font: ChatTheme.small, color: ChatTheme.secondaryText,
                             style: paragraph(before: 6)))
        }
        return text
    }

    static func duration(_ milliseconds: Int) -> String {
        let seconds = Double(milliseconds) / 1000
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let whole = Int(seconds.rounded())
        return "\(whole / 60) min \(whole % 60) s"
    }

    // MARK: - Pieces

    private var bubbleStyle: NSMutableParagraphStyle {
        let style = paragraph(before: 14, indent: 40)
        style.paragraphSpacing = 4
        return style
    }

    private func paragraph(before: CGFloat, indent: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.lineBreakMode = .byWordWrapping
        return style
    }

    private func line(_ string: String, font: NSFont = ChatTheme.body, color: NSColor = ChatTheme.text,
                      style: NSParagraphStyle, extra: [NSAttributedString.Key: Any] = [:], toggle: ChatItem? = nil) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        attributes.merge(extra) { $1 }
        let result = NSMutableAttributedString(string: string, attributes: attributes)
        if let toggle { result.append(arrow(for: toggle, font: font)) }
        result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
        // Only the item's first paragraph keeps the space above it.
        if let firstBreak = string.firstIndex(of: "\n"), style.paragraphSpacingBefore > 0,
           let inner = style.mutableCopy() as? NSMutableParagraphStyle {
            inner.paragraphSpacingBefore = 0
            let start = NSRange(string.startIndex..<firstBreak, in: string).upperBound + 1
            result.addAttribute(.paragraphStyle, value: inner, range: NSRange(location: start, length: result.length - start))
        }
        return result
    }

    private func arrow(for item: ChatItem, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: item.isExpanded ? "  \u{25BE}" : "  \u{203A}", attributes: [
            .font: font, .foregroundColor: ChatTheme.secondaryText, .link: ChatLink.url(.toggle(itemID: item.id)),
        ])
    }

    private func toolLine(_ calls: [ToolCall], item: ChatItem) -> NSAttributedString {
        let statuses = calls.map(\.status)
        let status: ToolStatus = statuses.contains(.running) ? .running
            : statuses.contains(.failed) ? .failed : statuses.contains(.denied) ? .denied : .succeeded
        let (symbol, color): (String, NSColor) = switch status {
        case .running: ("\u{25CB}", ChatTheme.secondaryText)
        case .succeeded: ("\u{2713}", ChatTheme.succeeded)
        case .failed: ("\u{2715}", ChatTheme.error)
        case .denied: ("\u{2298}", ChatTheme.secondaryText)
        }
        let style = paragraph(before: 6)
        let text = NSMutableAttributedString(string: symbol + " ", attributes: [.font: ChatTheme.small, .foregroundColor: color, .paragraphStyle: style])
        text.append(line(ToolSummary.group(calls, root: root), font: ChatTheme.small, color: ChatTheme.text, style: style, toggle: item))
        return text
    }

    private func toolDetails(_ calls: [ToolCall]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let style = paragraph(before: 2, indent: 16)
        for call in calls {
            if calls.count > 1 {
                text.append(line(ToolSummary.make(name: call.name, input: call.input, root: root).title,
                                 font: ChatTheme.small, color: ChatTheme.text, style: style))
            }
            let input = Self.inputText(name: call.name, input: call.input)
            if !input.isEmpty { text.append(line(input, font: ChatTheme.code(11), color: ChatTheme.secondaryText, style: style)) }
            if let result = call.result, !result.isEmpty {
                text.append(line(result, font: ChatTheme.code(11), color: ChatTheme.text, style: style))
            }
        }
        return text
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
        let title = ToolSummary.make(name: request.toolName, input: request.input, root: root).title
        let style = paragraph(before: 8)
        switch state {
        case .open:
            let attachment = ChatCardAttachment(card: ChatCardView(request: request, title: title))
            let text = NSMutableAttributedString(attachment: attachment)
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            text.append(NSAttributedString(string: "\n", attributes: [.font: ChatTheme.body, .paragraphStyle: style]))
            return text
        case .answered(let summary):
            return line(summary, font: ChatTheme.small, color: ChatTheme.secondaryText, style: style)
        case .unanswered:
            return line("Not answered (Claude Code stopped): \(title)", font: ChatTheme.small, color: ChatTheme.secondaryText, style: style)
        }
    }
}
