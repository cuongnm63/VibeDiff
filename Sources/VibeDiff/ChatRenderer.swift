import AppKit
import VibeDiffCore

/// Turns one chat item into the text that stands for it in the conversation; every result ends with "\n".
/// Keeps tool titles once computed: making one resolves paths on disk.
final class ChatRenderer {
    let root: URL
    /// The text container's width; a user bubble is pushed to its right edge.
    var width: CGFloat = 0
    private var summaries: [String: ToolSummary] = [:]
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
            if queued {
                let style = paragraph(before: 2)
                style.alignment = .right
                style.tailIndent = -ChatLayoutFragment.bubblePadding
                text.append(line("Queued", font: ChatTheme.small, color: ChatTheme.secondaryText, style: style))
            }
        case .text(let markdown, let streaming):
            text.append(self.markdown(markdown, streaming: streaming))
        case .thinking(let thought, _):
            text.append(line("Thinking", font: ChatTheme.small, color: ChatTheme.secondaryText, style: paragraph(before: 8),
                             toggle: item))
            if item.isExpanded {
                text.append(line(thought, font: ChatTheme.small, color: ChatTheme.secondaryText, style: paragraph(before: 2, indent: 16)))
            }
        case .tools(let calls):
            text.append(toolLine(calls, item: item, indent: 0))
            if item.isExpanded { text.append(toolDetails(calls, indent: 16)) }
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
        Self.keepSpaceOnFirstParagraph(result)
        return result
    }

    /// Only the first paragraph of a piece keeps the space above it.
    private static func keepSpaceOnFirstParagraph(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        let firstBreak = string.range(of: "\n")
        guard firstBreak.location != NSNotFound, NSMaxRange(firstBreak) < text.length,
              let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
              style.paragraphSpacingBefore > 0, let inner = style.mutableCopy() as? NSMutableParagraphStyle else { return }
        inner.paragraphSpacingBefore = 0
        let start = NSMaxRange(firstBreak)
        text.addAttribute(.paragraphStyle, value: inner, range: NSRange(location: start, length: text.length - start))
    }

    private func arrow(for item: ChatItem, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: item.isExpanded ? "  \u{25BE}" : "  \u{203A}", attributes: [
            .font: font, .foregroundColor: ChatTheme.secondaryText, .link: ChatLink.url(.toggle(itemID: item.id)),
        ])
    }

    // MARK: - User bubble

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
            let style = paragraph(before: index == 0 ? 16 : 0, indent: indent)
            style.tailIndent = -pad
            if index == paragraphs.count - 1 { style.paragraphSpacing = pad }
            let decoration = ChatDecoration(fill: .bubble(width: shown), isFirst: index == 0, isLast: index == paragraphs.count - 1)
            text.append(NSAttributedString(string: part + "\n", attributes: [
                .font: font, .foregroundColor: ChatTheme.text, .paragraphStyle: style, .chatDecoration: decoration,
            ]))
        }
        return text
    }

    // MARK: - Markdown

    func markdown(_ source: String, streaming: Bool) -> NSAttributedString {
        let text = NSMutableAttributedString()
        var previous: MarkdownDocument.Kind?
        for block in MarkdownDocument(markdown: source).blocks {
            text.append(render(block, after: previous, streaming: streaming))
            previous = block.kind
        }
        if text.length == 0 { text.append(line("", style: paragraph(before: 8))) }
        return text
    }

    private static let quoteStep: CGFloat = 14
    private static let listStep: CGFloat = 20

    private func render(_ block: MarkdownDocument.Block, after previous: MarkdownDocument.Kind?, streaming: Bool) -> NSAttributedString {
        let quote = CGFloat(block.quoteDepth) * Self.quoteStep
        let color = block.quoteDepth > 0 ? ChatTheme.secondaryText : ChatTheme.text
        let decoration = block.quoteDepth > 0 ? ChatDecoration(quoteDepth: block.quoteDepth) : nil
        func finish(_ text: NSMutableAttributedString, _ style: NSParagraphStyle) -> NSAttributedString {
            text.append(NSAttributedString(string: "\n"))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.paragraphStyle, value: style, range: whole)
            text.enumerateAttribute(.font, in: whole) { value, range, _ in
                if value == nil { text.addAttribute(.font, value: ChatTheme.body, range: range) }
            }
            if let decoration { text.addAttribute(.chatDecoration, value: decoration, range: whole) }
            Self.keepSpaceOnFirstParagraph(text)
            return text
        }
        switch block.kind {
        case .paragraph:
            return finish(inlines(block.inlines, font: ChatTheme.body, color: color), paragraph(before: 8, indent: quote))
        case .heading(let level):
            return finish(inlines(block.inlines, font: ChatTheme.heading(level), color: color), paragraph(before: 14, indent: quote))
        case .listItem(let depth, let marker):
            let indent = quote + CGFloat(depth + 1) * Self.listStep
            let isItem: Bool = if case .listItem = previous { true } else { false }
            let style = paragraph(before: isItem ? 3 : 8, indent: indent)
            style.firstLineHeadIndent = indent - Self.listStep
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            let text = NSMutableAttributedString(string: marker + "\t", attributes: [.font: ChatTheme.body, .foregroundColor: ChatTheme.secondaryText])
            text.append(inlines(block.inlines, font: ChatTheme.body, color: color))
            return finish(text, style)
        case .code(let language, let code):
            return codeBlock(code, language: streaming ? nil : language.flatMap(Language.init(markdownHint:)), quoteDepth: block.quoteDepth)
        case .table(let header, let rows):
            return finish(table(header: header, rows: rows, color: color), paragraph(before: 8, indent: quote))
        case .rule:
            let text = NSMutableAttributedString(string: "---", attributes: [.foregroundColor: NSColor.clear, .font: ChatTheme.small])
            text.append(NSAttributedString(string: "\n"))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.paragraphStyle, value: paragraph(before: 8, indent: quote), range: whole)
            text.addAttribute(.chatDecoration, value: ChatDecoration(quoteDepth: block.quoteDepth, isRule: true), range: whole)
            return text
        }
    }

    private func inlines(_ inlines: [MarkdownDocument.Inline], font: NSFont, color: NSColor, code codeFont: NSFont = ChatTheme.code(12)) -> NSMutableAttributedString {
        let text = NSMutableAttributedString()
        for inline in inlines {
            switch inline {
            case .lineBreak:
                text.append(NSAttributedString(string: "\u{2028}", attributes: [.font: font]))
            case .text(let string, let style):
                var attributes: [NSAttributedString.Key: Any] = [.font: Self.font(font, style, code: codeFont), .foregroundColor: color]
                if style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if style.contains(.code) { attributes[.backgroundColor] = ChatTheme.codeBackground }
                text.append(NSAttributedString(string: string, attributes: attributes))
            case .link(let string, let address):
                var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                if let url = URL(string: address), case .web(let web)? = ChatLink(url) {
                    attributes[.link] = web
                    attributes[.foregroundColor] = ChatTheme.link
                }
                text.append(NSAttributedString(string: string, attributes: attributes))
            }
        }
        return text
    }

    private static func font(_ base: NSFont, _ style: MarkdownDocument.Style, code: NSFont) -> NSFont {
        var font = style.contains(.code) ? code : base
        if style.contains(.strong) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if style.contains(.emphasis) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }

    /// One paragraph per line, so the background reads as one block; colored only when complete.
    private func codeBlock(_ code: String, language: Language?, quoteDepth: Int) -> NSAttributedString {
        let font = ChatTheme.code(12)
        let lines = code.components(separatedBy: "\n")
        let quote = CGFloat(quoteDepth) * Self.quoteStep
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let style = paragraph(before: index == 0 ? 8 + ChatLayoutFragment.codePadding : 0,
                                  indent: quote + ChatLayoutFragment.codePadding)
            style.tailIndent = -ChatLayoutFragment.codePadding
            if index == lines.count - 1 { style.paragraphSpacing = ChatLayoutFragment.codePadding }
            let decoration = ChatDecoration(fill: .code, quoteDepth: quoteDepth, isFirst: index == 0, isLast: index == lines.count - 1)
            text.append(NSAttributedString(string: line + "\n", attributes: [
                .font: font, .foregroundColor: ChatTheme.text, .paragraphStyle: style, .chatDecoration: decoration,
            ]))
        }
        if let language { color(text, code: code, language: language) }
        return text
    }

    private func color(_ text: NSMutableAttributedString, code: String, language: Language) {
        let lines = TextLines(code)
        guard let tree = SyntaxTree(lines, language: language) else { return }
        let spans = tree.spans(in: 0..<lines.count)
        var start = 0
        for (index, line) in code.components(separatedBy: "\n").enumerated() {
            if index < spans.count {
                for span in spans[index] {
                    guard let color = Theme.color(for: span.kind) else { continue }
                    text.addAttribute(.foregroundColor, value: color,
                                      range: NSRange(location: start + span.utf16Range.lowerBound, length: span.utf16Range.count))
                }
            }
            start += line.utf16.count + 1
        }
    }

    /// Cells padded to their column's width in characters, so the monospaced rows line up without a text table.
    private func table(header: [[MarkdownDocument.Inline]], rows: [[[MarkdownDocument.Inline]]], color: NSColor) -> NSMutableAttributedString {
        let font = ChatTheme.code(12)
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let headerCells = header.map { inlines($0, font: bold, color: color, code: bold) }
        let bodyCells = rows.map { $0.map { inlines($0, font: font, color: color, code: font) } }
        let columns = ([headerCells] + bodyCells).map(\.count).max() ?? 0
        var widths = [Int](repeating: 0, count: columns)
        for row in [headerCells] + bodyCells {
            for (column, cell) in row.enumerated() { widths[column] = max(widths[column], cell.string.count) }
        }
        let rule: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ChatTheme.secondaryText]
        let text = NSMutableAttributedString()
        func add(_ row: [NSMutableAttributedString]) {
            for column in 0..<columns {
                if column > 0 { text.append(NSAttributedString(string: " \u{2502} ", attributes: rule)) }
                let cell = column < row.count ? row[column] : NSMutableAttributedString()
                text.append(cell)
                let pad = widths[column] - cell.string.count
                if pad > 0 { text.append(NSAttributedString(string: String(repeating: " ", count: pad), attributes: [.font: font])) }
            }
        }
        add(headerCells)
        text.append(NSAttributedString(string: "\n" + widths.map { String(repeating: "\u{2500}", count: $0) }.joined(separator: "\u{2500}\u{253C}\u{2500}"),
                                       attributes: rule))
        for row in bodyCells {
            text.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            add(row)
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
        let style = paragraph(before: indent > 0 ? 2 : 6, indent: indent)
        let text = NSMutableAttributedString(string: symbol + " ", attributes: [.font: ChatTheme.small, .foregroundColor: color])
        text.append(title(calls))
        text.append(arrow(for: item, font: ChatTheme.small))
        text.append(NSAttributedString(string: "\n", attributes: [.font: ChatTheme.small]))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    private func toolDetails(_ calls: [ToolCall], indent: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let style = paragraph(before: 2, indent: indent)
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
            return line(message, font: ChatTheme.small, color: ChatTheme.text, style: paragraph(before: 2, indent: indent))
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
        let style = paragraph(before: 8)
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

    private func openCard(_ request: PermissionRequest, title: String, draft: CardDraft) -> ChatCardView {
        switch request.toolName {
        case "AskUserQuestion" where !QuestionAnswers.questions(request).isEmpty:
            return QuestionCardView(request: request, title: title, draft: draft)
        case "ExitPlanMode":
            let plan = markdown(request.input["plan"]?.stringValue ?? "", streaming: false)
            return PlanCardView(request: request, title: title, plan: plan, draft: draft)
        default:
            return PermissionCardView(request: request, title: title, draft: draft)
        }
    }
}
