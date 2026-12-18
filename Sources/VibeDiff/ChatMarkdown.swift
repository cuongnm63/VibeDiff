import AppKit
import VibeDiffCore

/// Paragraph styles shared by the chat's renderers.
enum ChatStyle {
    static func paragraph(before: CGFloat, indent: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.lineBreakMode = .byWordWrapping
        return style
    }

    /// Only the first paragraph of a piece keeps the space above it.
    static func keepSpaceOnFirstParagraph(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        let firstBreak = string.range(of: "\n")
        guard firstBreak.location != NSNotFound, NSMaxRange(firstBreak) < text.length,
              let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
              style.paragraphSpacingBefore > 0, let inner = style.mutableCopy() as? NSMutableParagraphStyle else { return }
        inner.paragraphSpacingBefore = 0
        let start = NSMaxRange(firstBreak)
        text.addAttribute(.paragraphStyle, value: inner, range: NSRange(location: start, length: text.length - start))
    }
}

/// Markdown as chat text: paragraphs, lists, quotes, headings, tables as aligned monospaced rows, and code blocks
/// on a tinted background, colored once complete.
enum ChatMarkdown {
    /// `streaming`: the text may end inside a code fence, whose block then stays plain.
    static func render(_ source: String, streaming: Bool) -> NSAttributedString {
        let open = streaming && MarkdownDocument.Split(source[...]).fenceOpenAtEnd
        let (text, _) = blocks(source[...], plainLastCode: open, after: nil)
        if text.length == 0 { text.append(placeholder) }
        return text
    }

    /// What an answer without any block shows: an empty line.
    static var placeholder: NSAttributedString {
        NSAttributedString(string: "\n", attributes: [.font: ChatTheme.body, .paragraphStyle: ChatStyle.paragraph(before: 8)])
    }

    /// The blocks of `source`, the first one spaced as if it followed `previous`; also the kind of the last block.
    static func blocks(_ source: Substring, plainLastCode: Bool, after previous: MarkdownDocument.Kind?)
        -> (NSMutableAttributedString, MarkdownDocument.Kind?) {
        let text = NSMutableAttributedString()
        var previous = previous
        let blocks = MarkdownDocument(markdown: String(source)).blocks
        for (index, block) in blocks.enumerated() {
            text.append(render(block, after: previous, colored: !(plainLastCode && index == blocks.count - 1)))
            previous = block.kind
        }
        return (text, previous)
    }

    private static let quoteStep: CGFloat = 14
    private static let listStep: CGFloat = 20

    private static func render(_ block: MarkdownDocument.Block, after previous: MarkdownDocument.Kind?, colored: Bool) -> NSAttributedString {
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
            ChatStyle.keepSpaceOnFirstParagraph(text)
            return text
        }
        switch block.kind {
        case .paragraph:
            return finish(inlines(block.inlines, font: ChatTheme.body, color: color), ChatStyle.paragraph(before: 8, indent: quote))
        case .heading(let level):
            return finish(inlines(block.inlines, font: ChatTheme.heading(level), color: color), ChatStyle.paragraph(before: 14, indent: quote))
        case .listItem(let depth, let marker):
            let indent = quote + CGFloat(depth + 1) * Self.listStep
            let isItem: Bool = if case .listItem = previous { true } else { false }
            let style = ChatStyle.paragraph(before: isItem ? 3 : 8, indent: indent)
            style.firstLineHeadIndent = indent - Self.listStep
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            let text = NSMutableAttributedString(string: marker + "\t", attributes: [.font: ChatTheme.body, .foregroundColor: ChatTheme.secondaryText])
            text.append(inlines(block.inlines, font: ChatTheme.body, color: color))
            return finish(text, style)
        case .code(let language, let code):
            return codeBlock(code, language: colored ? language.flatMap(Language.init(markdownHint:)) : nil, quoteDepth: block.quoteDepth)
        case .table(let header, let rows):
            return finish(table(header: header, rows: rows, color: color), ChatStyle.paragraph(before: 8, indent: quote))
        case .rule:
            let text = NSMutableAttributedString(string: "---", attributes: [.foregroundColor: NSColor.clear, .font: ChatTheme.small])
            text.append(NSAttributedString(string: "\n"))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.paragraphStyle, value: ChatStyle.paragraph(before: 8, indent: quote), range: whole)
            text.addAttribute(.chatDecoration, value: ChatDecoration(quoteDepth: block.quoteDepth, isRule: true), range: whole)
            return text
        }
    }

    private static func inlines(_ inlines: [MarkdownDocument.Inline], font: NSFont, color: NSColor, code codeFont: NSFont = ChatTheme.code(12)) -> NSMutableAttributedString {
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

    /// One paragraph per line, so the background reads as one block.
    private static func codeBlock(_ code: String, language: Language?, quoteDepth: Int) -> NSAttributedString {
        let font = ChatTheme.code(12)
        let lines = code.components(separatedBy: "\n")
        let quote = CGFloat(quoteDepth) * Self.quoteStep
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let style = ChatStyle.paragraph(before: index == 0 ? 8 + ChatLayoutFragment.codePadding : 0,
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

    private static func color(_ text: NSMutableAttributedString, code: String, language: Language) {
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
    private static func table(header: [[MarkdownDocument.Inline]], rows: [[[MarkdownDocument.Inline]]], color: NSColor) -> NSMutableAttributedString {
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
}

/// One answer while it streams: the blocks before the last safe cut are rendered once and kept, so a frame parses
/// only the text after it. The result reads as `ChatMarkdown.render` of the whole text.
final class ChatMarkdownStream {
    private var stableSource = ""
    private let stable = NSMutableAttributedString()
    private var previous: MarkdownDocument.Kind?
    /// Off for good once a link reference definition shows up: it changes blocks on both sides of any cut.
    private var cuttable = true
    private var shown = 0

    /// `kept`: how many characters at the start of the previous result are unchanged; the new result is `stable` then `tail`.
    func render(_ source: String, streaming: Bool) -> (stable: NSAttributedString, kept: Int, tail: NSAttributedString) {
        var kept = shown
        var open = source[...]
        var split: MarkdownDocument.Split
        if cuttable, source.utf8.starts(with: stableSource.utf8) {
            open = source[source.utf8.index(source.startIndex, offsetBy: stableSource.utf8.count)...]
            split = MarkdownDocument.Split(open)
        } else {
            reset()
            kept = 0
            split = MarkdownDocument.Split(open)
        }
        if cuttable, !split.definitions.isEmpty {
            cuttable = false
            reset()
            kept = 0
            open = source[...]
            split = MarkdownDocument.Split(open)
        }
        if cuttable, let offset = split.offset {
            let cut = open.utf8.index(open.startIndex, offsetBy: offset)
            let (closed, last) = ChatMarkdown.blocks(open[..<cut], plainLastCode: false, after: previous)
            stable.append(closed)
            previous = last
            stableSource += open[..<cut]
            open = open[cut...]
        }
        let (tail, _) = ChatMarkdown.blocks(open, plainLastCode: streaming && split.fenceOpenAtEnd, after: previous)
        if stable.length == 0, tail.length == 0 { tail.append(ChatMarkdown.placeholder) }
        shown = stable.length
        return (stable, min(kept, stable.length), tail)
    }

    private func reset() {
        stableSource = ""
        stable.setAttributedString(NSAttributedString())
        previous = nil
    }
}
