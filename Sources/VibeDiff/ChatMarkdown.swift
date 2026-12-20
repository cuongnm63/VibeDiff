import AppKit
import VibeDiffCore

/// Paragraph styles shared by the chat's renderers.
nonisolated enum ChatStyle {
    static func paragraph(before: CGFloat, indent: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = 3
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

/// Markdown as chat text: paragraphs, lists, quotes, headings, tables whose cells wrap within `width`, and code blocks
/// in a box, colored once complete.
nonisolated enum ChatMarkdown {
    /// Pays the one-time costs off the main thread: the highlight queries, the markdown parser and the fonts.
    static func prepare() {
        SyntaxTree.prepareQueries()
        _ = render("# A\n\n*b* **c** `d`\n\n- e\n\n> f\n\n```ts\nlet g = 1\n```\n\n| h |\n|---|\n| i |\n", streaming: false)
    }

    /// `streaming`: the text may end inside a code fence, whose block then stays plain.
    /// `width`: that of the text container, which only tables need; without one they are as wide as their text.
    static func render(_ source: String, streaming: Bool, width: CGFloat = .greatestFiniteMagnitude) -> NSAttributedString {
        let open = streaming && MarkdownDocument.Split(source[...]).fenceOpenAtEnd
        let (text, _) = blocks(source, plainLastCode: open, after: nil, width: width)
        if text.length == 0 { text.append(placeholder) }
        return text
    }

    /// What an answer without any block shows: an empty line.
    static var placeholder: NSAttributedString {
        NSAttributedString(string: "\n", attributes: [.font: ChatTheme.body, .paragraphStyle: ChatStyle.paragraph(before: 10)])
    }

    /// The blocks of `source`, the first one spaced as if it followed `previous`; also the kind of the last block.
    static func blocks(_ source: String, plainLastCode: Bool, after previous: MarkdownDocument.Kind?, width: CGFloat)
        -> (NSMutableAttributedString, MarkdownDocument.Kind?) {
        let text = NSMutableAttributedString()
        var previous = previous
        let blocks = MarkdownDocument(markdown: source).blocks
        for (index, block) in blocks.enumerated() {
            text.append(render(block, after: previous, colored: !(plainLastCode && index == blocks.count - 1), width: width))
            previous = block.kind
        }
        return (text, previous)
    }

    private static let quoteStep: CGFloat = 14
    private static let listStep: CGFloat = 22

    private static func render(_ block: MarkdownDocument.Block, after previous: MarkdownDocument.Kind?, colored: Bool, width: CGFloat) -> NSAttributedString {
        let quote = CGFloat(block.quoteDepth) * Self.quoteStep
        let color = block.quoteDepth > 0 ? ChatTheme.secondaryText : ChatTheme.text
        func finish(_ text: NSMutableAttributedString, _ style: NSParagraphStyle) -> NSAttributedString {
            text.append(NSAttributedString(string: "\n"))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.paragraphStyle, value: style, range: whole)
            text.enumerateAttribute(.font, in: whole) { value, range, _ in
                if value == nil { text.addAttribute(.font, value: ChatTheme.body, range: range) }
            }
            // The boxes around names in the text are drawn with it.
            var hasCode = false
            text.enumerateAttribute(.chatInlineCode, in: whole) { value, _, _ in if value != nil { hasCode = true } }
            let decoration = block.quoteDepth > 0 || hasCode ? ChatDecoration(quoteDepth: block.quoteDepth) : nil
            if let decoration { text.addAttribute(.chatDecoration, value: decoration, range: whole) }
            ChatStyle.keepSpaceOnFirstParagraph(text)
            return text
        }
        switch block.kind {
        case .paragraph:
            return finish(inlines(block.inlines, font: ChatTheme.body, color: color), ChatStyle.paragraph(before: 10, indent: quote))
        case .heading(let level):
            return finish(inlines(block.inlines, font: ChatTheme.heading(level), color: block.quoteDepth > 0 ? color : ChatTheme.strongText), ChatStyle.paragraph(before: level < 3 ? 20 : 16, indent: quote))
        case .listItem(let depth, let marker):
            let indent = quote + CGFloat(depth + 1) * Self.listStep
            let isItem: Bool = if case .listItem = previous { true } else { false }
            let style = ChatStyle.paragraph(before: isItem ? 5 : 10, indent: indent)
            style.firstLineHeadIndent = indent - Self.listStep
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            let text = NSMutableAttributedString(string: marker + "\t", attributes: [.font: ChatTheme.body, .foregroundColor: ChatTheme.secondaryText])
            text.append(inlines(block.inlines, font: ChatTheme.body, color: color))
            return finish(text, style)
        case .code(let language, let code):
            return codeBlock(code, language: colored ? language : nil, quoteDepth: block.quoteDepth)
        case .table(let header, let rows):
            return table(header: header, rows: rows, color: color, quoteDepth: block.quoteDepth, width: width)
        case .rule:
            let text = NSMutableAttributedString(string: "---", attributes: [.foregroundColor: NSColor.clear, .font: ChatTheme.small])
            text.append(NSAttributedString(string: "\n"))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.paragraphStyle, value: ChatStyle.paragraph(before: 14, indent: quote), range: whole)
            text.addAttribute(.chatDecoration, value: ChatDecoration(quoteDepth: block.quoteDepth, isRule: true), range: whole)
            return text
        }
    }

    private static func inlines(_ inlines: [MarkdownDocument.Inline], font: NSFont, color: NSColor, code codeFont: NSFont? = nil) -> NSMutableAttributedString {
        // A monospaced font looks larger than the text around it.
        let codeFont = codeFont ?? ChatTheme.code(font.pointSize * 0.89), text = NSMutableAttributedString()
        for inline in inlines {
            switch inline {
            case .lineBreak:
                text.append(NSAttributedString(string: "\u{2028}", attributes: [.font: font]))
            case .text(let string, let style):
                var attributes: [NSAttributedString.Key: Any] = [.font: Self.font(font, style, code: codeFont), .foregroundColor: color]
                if style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if style.contains(.strong) { attributes[.foregroundColor] = ChatTheme.strongText }
                if style.contains(.code) {
                    attributes[.foregroundColor] = ChatTheme.inlineCode
                    attributes[.chatInlineCode] = true
                    // Room for the box, before and after.
                    if text.length > 0 { text.addAttribute(.kern, value: ChatLayoutFragment.codeMargin, range: NSRange(location: text.length - 1, length: 1)) }
                }
                text.append(NSAttributedString(string: string, attributes: attributes))
                if style.contains(.code), !string.isEmpty { text.addAttribute(.kern, value: ChatLayoutFragment.codeMargin, range: (text.string as NSString).rangeOfComposedCharacterSequence(at: text.length - 1)) }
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

    /// Through the descriptor, not NSFontManager, so it can run off the main thread.
    private static func with(_ trait: NSFontDescriptor.SymbolicTraits, _ font: NSFont) -> NSFont {
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait))
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    private static func font(_ base: NSFont, _ style: MarkdownDocument.Style, code: NSFont) -> NSFont {
        var font = style.contains(.code) ? code : base
        if style.contains(.strong) { font = with(.bold, font) }
        if style.contains(.emphasis) { font = with(.italic, font) }
        return font
    }

    private static func codeBlock(_ code: String, language: String?, quoteDepth: Int) -> NSAttributedString {
        let text = NSMutableAttributedString(string: code, attributes: [.font: ChatTheme.code(), .foregroundColor: ChatTheme.text])
        if let language { ChatCode.color(text, hint: language) }
        return ChatCode.box(text, before: 12, quoteDepth: quoteDepth)
    }

    private static let columnGap: CGFloat = 18, narrowestColumn: CGFloat = 48

    /// One paragraph per row with a line below it. Cells are cut into lines here: a text table would switch the view to TextKit 1.
    private static func table(header: [[MarkdownDocument.Inline]], rows: [[[MarkdownDocument.Inline]]], color: NSColor, quoteDepth: Int, width: CGFloat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: ChatTheme.bodySize - 1), bold = NSFont.systemFont(ofSize: ChatTheme.bodySize - 1, weight: .semibold)
        let cells = [header.map { inlines($0, font: bold, color: ChatTheme.strongText) }] + rows.map { $0.map { inlines($0, font: font, color: color) } }
        for cell in cells.joined() { cell.mutableString.replaceOccurrences(of: "\t", with: " ", range: NSRange(location: 0, length: cell.length)) }
        let columns = cells.map(\.count).max() ?? 0, indent = CGFloat(quoteDepth) * quoteStep
        guard columns > 0 else { return NSAttributedString() }
        var natural = [CGFloat](repeating: 0, count: columns)
        for row in cells { for (column, cell) in row.enumerated() { natural[column] = max(natural[column], ceil(cell.size().width) + 1) } }
        let widths = fit(natural, into: width - 2 * ChatLayoutFragment.linePadding - indent - CGFloat(columns - 1) * columnGap)
        var starts: [CGFloat] = [], next = indent
        for width in widths {
            starts.append(next)
            next += width + columnGap
        }
        let text = NSMutableAttributedString()
        for (index, row) in cells.enumerated() {
            let lines = row.enumerated().map { wrapped($0.element, widths[$0.offset]) }, line = NSMutableAttributedString()
            for number in 0..<max(1, lines.map(\.count).max() ?? 0) {
                if number > 0 { line.append(NSAttributedString(string: "\u{2028}", attributes: [.font: font])) }
                for column in 0..<columns {
                    if column > 0 { line.append(NSAttributedString(string: "\t", attributes: [.font: font])) }
                    if column < lines.count, number < lines[column].count { line.append(lines[column][number]) }
                }
            }
            line.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            let style = ChatStyle.paragraph(before: index == 0 ? 12 : 5, indent: indent)
            style.paragraphSpacing = 6
            style.tabStops = starts.dropFirst().map { NSTextTab(textAlignment: .left, location: $0) }
            let decoration = ChatDecoration(quoteDepth: quoteDepth, rowWidth: next - columnGap - indent, isFirst: index == 0, isLast: index == cells.count - 1)
            line.addAttributes([.paragraphStyle: style, .chatDecoration: decoration], range: NSRange(location: 0, length: line.length))
            text.append(line)
        }
        return text
    }

    /// The wide columns share what the narrow ones leave.
    static func fit(_ natural: [CGFloat], into room: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > room else { return natural }
        var widths = natural, wide = Array(natural.indices), left = room
        while !wide.isEmpty {
            let share = max(narrowestColumn, left / CGFloat(wide.count)), fitting = wide.filter { natural[$0] <= share }
            guard !fitting.isEmpty else {
                for column in wide { widths[column] = floor(share) }
                break
            }
            left -= fitting.reduce(0) { $0 + natural[$1] }
            wide.removeAll(where: fitting.contains)
        }
        return widths
    }

    private static func wrapped(_ cell: NSAttributedString, _ width: CGFloat) -> [NSAttributedString] {
        let string = cell.string as NSString
        guard cell.length > 0, cell.size().width > width || string.range(of: "\u{2028}").location != NSNotFound else { return [cell] }
        let typesetter = CTTypesetterCreateWithAttributedString(cell)
        var lines: [NSAttributedString] = [], start = 0
        while start < cell.length {
            var end = start + max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            let after = end
            while end > start, [0x20, 0x2028].contains(string.character(at: end - 1)) { end -= 1 }
            lines.append(cell.attributedSubstring(from: NSRange(location: start, length: end - start)))
            start = after
        }
        return lines
    }
}

/// Code in the chat: its box and its colors.
nonisolated enum ChatCode {
    /// Larger pieces stay plain where the main thread renders them.
    static let colorLimit = 20_000

    /// One paragraph per line, so that the background reads as one block. The lines between the first and the last share their attributes.
    static func box(_ text: NSMutableAttributedString, before: CGFloat, quoteDepth: Int = 0, inset: CGFloat = 0) -> NSAttributedString {
        text.append(NSAttributedString(string: "\n", attributes: [.font: ChatTheme.code()]))
        let pad = ChatLayoutFragment.codePadding, string = text.string as NSString
        func set(_ range: NSRange, isFirst: Bool, isLast: Bool) {
            let style = ChatStyle.paragraph(before: isFirst ? before + pad : 0, indent: CGFloat(quoteDepth) * ChatLayoutFragment.quoteStep + inset + pad)
            style.tailIndent = -pad
            // Between lines that were wrapped and between others there is the same room.
            style.lineSpacing = 2.5
            style.paragraphSpacing = isLast ? pad + 2 : 0
            text.addAttributes([.paragraphStyle: style, .chatDecoration: ChatDecoration(fill: .code, quoteDepth: quoteDepth, inset: inset, isFirst: isFirst, isLast: isLast)], range: range)
        }
        let first = string.paragraphRange(for: NSRange(location: 0, length: 0)), last = string.paragraphRange(for: NSRange(location: string.length - 1, length: 0))
        if first.location == last.location { set(first, isFirst: true, isLast: true) } else {
            set(first, isFirst: true, isLast: false)
            if NSMaxRange(first) < last.location { set(NSRange(location: NSMaxRange(first), length: last.location - NSMaxRange(first)), isFirst: false, isLast: false) }
            set(last, isFirst: false, isLast: true)
        }
        return text
    }

    /// `hint`: what stands after the opening backticks.
    static func color(_ text: NSMutableAttributedString, hint: String) {
        if hint.split(whereSeparator: \.isWhitespace).first?.lowercased() == "diff" { return colorChanges(text) }
        color(text, Language(markdownHint: hint), LineColors.Kind(markdownHint: hint))
    }

    static func color(_ text: NSMutableAttributedString, path: String) { color(text, Language(path: path), LineColors.Kind(path: path)) }

    private static func color(_ text: NSMutableAttributedString, _ language: Language?, _ kind: LineColors.Kind?) {
        let lines = TextLines(text.string), all = 0..<lines.count
        guard let found = language.flatMap({ SyntaxTree(lines, language: $0) })?.spans(in: all) ?? kind.flatMap({ LineColors(lines, kind: $0) })?.spans(in: all) else { return }
        var start = 0
        for (index, line) in text.string.components(separatedBy: "\n").enumerated() where index < found.count {
            for span in found[index] {
                if let color = Theme.color(for: span.kind) {
                    text.addAttribute(.foregroundColor, value: color, range: NSRange(location: start + span.utf16Range.lowerBound, length: span.utf16Range.count))
                }
            }
            start += line.utf16.count + 1
        }
    }

    private static func colorChanges(_ text: NSMutableAttributedString) {
        var start = 0
        for line in text.string.components(separatedBy: "\n") {
            let color = line.hasPrefix("+") ? ChatTheme.added : line.hasPrefix("-") ? ChatTheme.removed : line.hasPrefix("@@") ? ChatTheme.secondaryText : nil
            if let color { text.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: line.utf16.count)) }
            start += line.utf16.count + 1
        }
    }
}

/// What a stream renders from the text after its kept part: the blocks before the last cut, and the rest.
nonisolated struct ChatMarkdownStep: @unchecked Sendable {
    /// UTF-8 bytes of the text that the closed blocks cover.
    let closedLength: Int
    let closed: NSAttributedString
    let last: MarkdownDocument.Kind?
    let tail: NSAttributedString
    let definitions: [String]

    /// `definitions`: those found earlier, put before each part so references resolve as in the whole text.
    init(_ open: Substring, after previous: MarkdownDocument.Kind?, definitions known: [String], streaming: Bool, width: CGFloat) {
        let split = MarkdownDocument.Split(open)
        definitions = known + split.definitions.filter { !known.contains($0) }
        let prefix = definitions.isEmpty ? "" : definitions.joined(separator: "\n") + "\n\n"
        var rest = open
        var last = previous
        if let offset = split.offset {
            let cut = open.utf8.index(open.startIndex, offsetBy: offset)
            let (text, kind) = ChatMarkdown.blocks(prefix + open[..<cut], plainLastCode: false, after: previous, width: width)
            closed = text
            last = kind
            closedLength = offset
            rest = open[cut...]
        } else {
            closed = NSAttributedString()
            closedLength = 0
        }
        self.last = last
        tail = ChatMarkdown.blocks(prefix + rest, plainLastCode: streaming && split.fenceOpenAtEnd, after: last, width: width).0
    }
}

/// How one text becomes another, found off the main thread: replacing an attribute run in the text view costs about as
/// much as rendering it, so only whole paragraphs that differ are replaced, a few thousand characters per frame.
nonisolated struct ChatTextChange: @unchecked Sendable {
    struct Piece {
        let oldStart: Int, oldEnd: Int, newStart: Int, newEnd: Int
        /// The new text of the piece, cut here so that the main thread only hands it on.
        let text: NSAttributedString

        init(oldStart: Int, oldEnd: Int, newStart: Int, newEnd: Int, in new: NSAttributedString) {
            self.oldStart = oldStart
            self.oldEnd = oldEnd
            self.newStart = newStart
            self.newEnd = newEnd
            text = new.attributedSubstring(from: NSRange(location: newStart, length: newEnd - newStart))
        }
    }

    static let pieceLength = 4_000

    let pieces: [Piece]
    let new: NSAttributedString

    init(from old: NSAttributedString, to new: NSAttributedString) {
        self.new = new
        let a = Array((old.string as NSString).utf16Characters), b = Array((new.string as NSString).utf16Characters)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        prefix = Self.sameAttributes(old, new, upTo: prefix)
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        suffix = Self.sameAttributesAtEnd(old, new, length: suffix)
        // Whole paragraphs: the region starts after a line break and ends with one.
        while prefix > 0, a[prefix - 1] != 0x0A { prefix -= 1 }
        while suffix > 0, suffix < a.count, a[a.count - suffix - 1] != 0x0A { suffix -= 1 }
        let oldEnd = a.count - suffix, newEnd = b.count - suffix
        guard prefix < oldEnd || prefix < newEnd else {
            pieces = []
            return
        }
        let oldBreaks = Self.paragraphEnds(a, prefix, oldEnd), newBreaks = Self.paragraphEnds(b, prefix, newEnd)
        guard oldEnd > prefix, oldBreaks.count <= newBreaks.count, newEnd - prefix > Self.pieceLength else {
            pieces = [Piece(oldStart: prefix, oldEnd: oldEnd, newStart: prefix, newEnd: newEnd, in: new)]
            return
        }
        // Paragraph by paragraph, in order: the old ones after a piece still stand for the same lines, so nothing shows
        // twice or out of order. Paragraphs the new text has in addition come with the last piece.
        var made: [Piece] = []
        var oldStart = prefix, newStart = prefix
        for (index, (oldBreak, newBreak)) in zip(oldBreaks, newBreaks).enumerated() {
            let isLast = index == oldBreaks.count - 1
            guard newBreak - newStart >= Self.pieceLength || isLast else { continue }
            let end = isLast ? newEnd : newBreak
            made.append(Piece(oldStart: oldStart, oldEnd: oldBreak, newStart: newStart, newEnd: end, in: new))
            oldStart = oldBreak
            newStart = end
        }
        pieces = made
    }

    private static func paragraphEnds(_ text: [UInt16], _ start: Int, _ end: Int) -> [Int] {
        var ends: [Int] = []
        for index in start..<end where text[index] == 0x0A { ends.append(index + 1) }
        if ends.last != end { ends.append(end) }
        return ends
    }

    private static func sameAttributes(_ a: NSAttributedString, _ b: NSAttributedString, upTo limit: Int) -> Int {
        var location = 0
        while location < limit {
            var first = NSRange(), second = NSRange()
            let one = a.attributes(at: location, effectiveRange: &first), two = b.attributes(at: location, effectiveRange: &second)
            guard NSDictionary(dictionary: one).isEqual(to: two) else { return location }
            location = min(NSMaxRange(first), NSMaxRange(second), limit)
        }
        return limit
    }

    private static func sameAttributesAtEnd(_ a: NSAttributedString, _ b: NSAttributedString, length: Int) -> Int {
        var matched = 0
        while matched < length {
            var first = NSRange(), second = NSRange()
            let one = a.attributes(at: a.length - 1 - matched, effectiveRange: &first)
            let two = b.attributes(at: b.length - 1 - matched, effectiveRange: &second)
            guard NSDictionary(dictionary: one).isEqual(to: two) else { return matched }
            matched = min(a.length - first.location, b.length - second.location, length)
        }
        return length
    }
}

private extension NSString {
    nonisolated var utf16Characters: [UInt16] {
        var buffer = [UInt16](repeating: 0, count: length)
        getCharacters(&buffer, range: NSRange(location: 0, length: length))
        return buffer
    }
}

/// Rendered text kept as immutable parts: adding one costs nothing on the main thread, and parts are joined in the
/// background, as replacing or appending attribute runs costs about as much as rendering them.
nonisolated struct ChatTextParts: @unchecked Sendable {
    private(set) var parts: [NSAttributedString] = []
    private(set) var length = 0

    mutating func append(_ part: NSAttributedString) {
        guard part.length > 0 else { return }
        parts.append(part)
        length += part.length
    }

    /// The characters from `start` to the end, joined.
    func joined(from start: Int = 0) -> NSMutableAttributedString {
        let text = NSMutableAttributedString()
        var offset = 0
        for part in parts {
            defer { offset += part.length }
            guard offset + part.length > start else { continue }
            text.append(offset >= start ? part : part.attributedSubstring(from: NSRange(location: start - offset, length: offset + part.length - start)))
        }
        return text
    }
}

/// One answer while it streams. The blocks before the last safe cut are rendered once and kept, so a frame renders only
/// the text after it: at once when it is short, otherwise in the background, where the latest text wins and the view
/// keeps what it shows until the result is in. A complete answer is rendered whole once, so it ends as a one-shot render
/// would. Results reach the view as edits of what it shows, a few thousand characters per frame.
final class ChatMarkdownStream {
    /// Text after the kept part up to this size is rendered on the main thread within a frame's budget.
    static let mainThreadLimit = 1_024

    /// Replace the characters in `range` of the item's text, as last shown, with `text`.
    struct Edit {
        let range: NSRange
        let text: NSAttributedString
    }

    var onReady: (() -> Void)?
    /// Told how long each block that takes in a background result ran on the main thread; for tests.
    var onMainThreadBlock: ((Duration) -> Void)?
    /// The complete answer's whole render was handed out; the stream can go.
    private(set) var isDone = false

    /// Of the text container.
    var width: CGFloat = .greatestFiniteMagnitude
    private var keptSource = ""
    private var kept = ChatTextParts()
    private var previous: MarkdownDocument.Kind?
    private var definitions: [String] = []
    /// What the view should end up showing after the kept part; nil until a render of the current text is in.
    private var tail: NSAttributedString?
    /// What the view shows: `shownHead`, then `shownTail`. `headIsKept` says `shownHead` is the start of `kept`.
    private var shownHead = ChatTextParts()
    private var shownTail: NSAttributedString = ChatMarkdown.placeholder
    private var headIsKept = true
    private var hasShown = false
    /// Changes whenever the view is given something to show, so a result made for older text is not used.
    private var shownVersion = 0
    /// Pieces of a change found in the background, handed out one per frame.
    private var pending: [Edit] = []
    private var finishesWhenApplied = false
    /// The complete answer came while pieces were still being handed out.
    private var completeAfterPieces = false
    /// Bumped whenever the kept part is dropped, so a result for an older state is ignored.
    private var generation = 0
    private var running = false
    private var waiting: String?
    /// Counts the streamed texts taken in, so a background result knows whether newer text came after it started.
    private var taken = 0
    private var wholeRequested: String?

    /// nil when nothing changed since the last output.
    func render(_ source: String, streaming: Bool) -> Edit? {
        if streaming { taken += 1 }
        if !pending.isEmpty {
            if streaming { waiting = source } else { completeAfterPieces = true }
            return nextPiece()
        }
        if !Self.hasPrefix(source, keptSource) { reset(keepingDefinitions: false) }
        guard streaming else { return complete(source) }
        // A second pass when new definitions dropped the kept part.
        for _ in 0..<2 where source.utf8.count - keptSource.utf8.count <= Self.mainThreadLimit {
            let open = source[source.utf8.index(source.startIndex, offsetBy: keptSource.utf8.count)...]
            if integrate(ChatMarkdownStep(open, after: previous, definitions: definitions, streaming: true, width: width), open: open) {
                return showTarget()
            }
        }
        waiting = source
        startNext()
        return nil
    }

    /// A comparison of bytes: walking the UTF-8 views element by element costs milliseconds at 50 KB.
    private static func hasPrefix(_ text: String, _ prefix: String) -> Bool {
        var text = text, prefix = prefix
        return text.withUTF8 { whole in
            prefix.withUTF8 { start in
                start.count <= whole.count && (start.isEmpty || memcmp(whole.baseAddress!, start.baseAddress!, start.count) == 0)
            }
        }
    }

    /// The text the view should show when it renders the item again whole: the latest render, or until there is one,
    /// what it showed before, or the plain text.
    func current(_ source: String) -> NSAttributedString {
        pending = []
        if let tail {
            let text = kept.joined()
            text.append(tail)
            shown(tail)
            shownVersion += 1
            if finishesWhenApplied { isDone = true }
            return text
        }
        if hasShown {
            let text = shownHead.joined()
            text.append(shownTail)
            return text
        }
        let style = ChatStyle.paragraph(before: 10)
        let plain = NSAttributedString(string: source.hasSuffix("\n") ? source : source + "\n",
                                       attributes: [.font: ChatTheme.body, .foregroundColor: ChatTheme.text, .paragraphStyle: style])
        shownHead = ChatTextParts()
        headIsKept = kept.length == 0
        shownTail = plain
        hasShown = true
        shownVersion += 1
        return plain
    }

    private func shown(_ tail: NSAttributedString) {
        shownHead = kept
        headIsKept = true
        shownTail = tail
        hasShown = true
    }

    /// From what is shown to the kept part and the latest tail, in one edit.
    private func showTarget() -> Edit {
        // After a reset the kept part was rendered again, so none of what is shown can stay.
        let from = headIsKept ? shownHead.length : 0
        let text = kept.joined(from: from)
        text.append(tail ?? ChatMarkdown.placeholder)
        let edit = Edit(range: NSRange(location: from, length: shownHead.length - from + shownTail.length), text: text)
        shown(tail ?? ChatMarkdown.placeholder)
        shownVersion += 1
        return edit
    }

    private func nextPiece() -> Edit {
        let piece = pending.removeFirst()
        shownVersion += 1
        if pending.isEmpty {
            shown(tail ?? ChatMarkdown.placeholder)
            if finishesWhenApplied { isDone = true }
            if !isDone { startNext() }
            if completeAfterPieces, !isDone {
                completeAfterPieces = false
                DispatchQueue.main.async { [weak self] in self?.onReady?() }
            }
        } else {
            DispatchQueue.main.async { [weak self] in self?.onReady?() }
        }
        return piece
    }

    /// Queues the pieces of a change that starts `base` characters into what is shown.
    private func take(_ change: ChatTextChange, base: Int) {
        pending = change.pieces.map { Edit(range: NSRange(location: base + $0.newStart, length: $0.oldEnd - $0.oldStart), text: $0.text) }
        guard pending.isEmpty else { return }
        shown(tail ?? ChatMarkdown.placeholder)
        shownVersion += 1
        if finishesWhenApplied { isDone = true }
    }

    private func complete(_ source: String) -> Edit? {
        if source.utf8.count <= Self.mainThreadLimit {
            isDone = true
            let whole = ChatMarkdown.render(source, streaming: false, width: width)
            return Edit(range: NSRange(location: 0, length: shownHead.length + shownTail.length), text: whole)
        }
        guard wholeRequested != source else { return nil }
        wholeRequested = source
        let generation = generation, version = shownVersion, width = width
        let head = shownHead, shownTail = ChatMarkdownText(self.shownTail)
        Task.detached(priority: .userInitiated) { [weak self] in
            let old = head.joined()
            old.append(shownTail.value)
            let change = ChatTextChange(from: old, to: ChatMarkdown.render(source, streaming: false, width: width))
            await MainActor.run {
                guard let self else { return }
                let started = ContinuousClock.now
                defer { self.onMainThreadBlock?(.now - started) }
                guard self.generation == generation, self.wholeRequested == source else { return }
                // The item was shown otherwise meanwhile: the change no longer starts from what is shown.
                guard self.shownVersion == version else {
                    self.wholeRequested = nil
                    self.onReady?()
                    return
                }
                self.kept = ChatTextParts()
                self.keptSource = ""
                self.tail = change.new
                self.finishesWhenApplied = true
                self.take(change, base: 0)
                self.onReady?()
            }
        }
        return nil
    }

    /// False when new definitions make the kept part stale: it was dropped, and the text is rendered again in full.
    private func integrate(_ step: ChatMarkdownStep, open: Substring) -> Bool {
        let added = step.definitions.count > definitions.count
        definitions = step.definitions
        if added, kept.length > 0 {
            reset(keepingDefinitions: true)
            return false
        }
        kept.append(step.closed)
        keptSource += open[..<open.utf8.index(open.startIndex, offsetBy: step.closedLength)]
        previous = step.last
        tail = step.tail
        return true
    }

    private func startNext() {
        guard !running, pending.isEmpty, wholeRequested == nil, let source = waiting else { return }
        waiting = nil
        running = true
        let generation = generation, base = keptSource.utf8.count, version = shownVersion, takenAtStart = taken, width = width
        let open = String(source.utf8.dropFirst(base)) ?? ""
        let previous = previous, definitions = definitions
        // The change covers what is shown from `from` on: all of it when the shown head is not the kept part.
        let from = headIsKept ? shownHead.length : 0
        let head = shownHead, shownTail = ChatMarkdownText(self.shownTail), kept = kept
        Task.detached(priority: .userInitiated) { [weak self] in
            let step = ChatMarkdownStep(open[...], after: previous, definitions: definitions, streaming: true, width: width)
            let old = head.joined(from: from)
            old.append(shownTail.value)
            let new = kept.joined(from: from)
            new.append(step.closed)
            new.append(step.tail)
            let change = ChatTextChange(from: old, to: new)
            await MainActor.run {
                guard let self else { return }
                let started = ContinuousClock.now
                defer { self.onMainThreadBlock?(.now - started) }
                self.running = false
                guard self.generation == generation, self.keptSource.utf8.count == base, self.shownVersion == version,
                      self.wholeRequested == nil else {
                    // Again only if nothing newer came meanwhile: newer text is shown already or waits its turn.
                    if self.waiting == nil, self.wholeRequested == nil, self.taken == takenAtStart { self.waiting = source }
                    return self.startNext()
                }
                if self.integrate(step, open: open[...]) {
                    self.take(change, base: from)
                } else if self.waiting == nil, self.taken == takenAtStart {
                    // New definitions dropped the kept part: render this text again with them.
                    self.waiting = source
                }
                if self.pending.isEmpty { self.startNext() } else { self.onReady?() }
            }
        }
    }

    private func reset(keepingDefinitions: Bool) {
        generation += 1
        headIsKept = false
        keptSource = ""
        kept = ChatTextParts()
        previous = nil
        if !keepingDefinitions { definitions = [] }
        tail = nil
        wholeRequested = nil
        finishesWhenApplied = false
    }
}

/// An attributed string handed between the main thread and a background task; nothing changes it after it is made.
nonisolated struct ChatMarkdownText: @unchecked Sendable {
    let value: NSAttributedString
    init(_ value: NSAttributedString) { self.value = value }
}
