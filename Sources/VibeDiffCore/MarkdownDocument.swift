import Foundation

/// Markdown as a list of blocks, parsed by Foundation; the UI turns each block into paragraphs.
public struct MarkdownDocument: Equatable, Sendable {
    public struct Style: OptionSet, Equatable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let emphasis = Style(rawValue: 1)
        public static let strong = Style(rawValue: 2)
        public static let strikethrough = Style(rawValue: 4)
        public static let code = Style(rawValue: 8)
    }

    public enum Inline: Equatable, Sendable { case text(String, Style), link(String, url: String), lineBreak }

    public enum Kind: Equatable, Sendable {
        /// `marker` is "•" or "3."; empty for a later paragraph of the same item.
        case paragraph, heading(Int), listItem(depth: Int, marker: String)
        case code(language: String?, text: String), table(header: [[Inline]], rows: [[[Inline]]]), rule
    }

    public struct Block: Equatable, Sendable {
        public let kind: Kind
        public let inlines: [Inline]
        public let quoteDepth: Int
    }

    public let blocks: [Block]

    public init(markdown: String) {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            blocks = markdown.isEmpty ? [] : [Block(kind: .paragraph, inlines: [.text(markdown, [])], quoteDepth: 0)]
            return
        }
        var builder = Builder()
        for run in parsed.runs {
            builder.add(String(parsed[run.range].characters), intent: run.presentationIntent,
                        inline: run.inlinePresentationIntent, link: run.link)
        }
        blocks = builder.finish()
    }
}

extension MarkdownDocument {
    /// Where streamed markdown can be cut, so that the text before it parses alone as it does in the whole document.
    /// A cut is the start of a complete, unindented line outside any fence, quote or HTML block: after a blank line,
    /// or at a bullet item with text (ordered items are numbered by their list, so they are never cut).
    /// Fences and definitions are found inside quotes and list items too; a fence opened inside a list item ends when
    /// a line is indented less than the item's text.
    public struct Split: Equatable, Sendable {
        /// UTF-8 offset of the last cut in the text; nil when there is none.
        public let offset: Int?
        /// The text ends inside a fenced code block.
        public let fenceOpenAtEnd: Bool
        /// Link reference definitions on complete lines, as `[label]: destination`; they reach across any cut.
        public let definitions: [String]

        public init(_ text: Substring) {
            var scanner = Scanner()
            let bytes = Array(text.utf8)
            var start = 0
            while start < bytes.count {
                let newline = bytes[start...].firstIndex(of: 0x0A)
                let end = newline ?? bytes.count
                scanner.add(bytes[start..<end], at: start, complete: newline != nil)
                start = end + 1
            }
            offset = scanner.cut
            fenceOpenAtEnd = scanner.fence != nil
            definitions = scanner.definitions
        }
    }
}

private struct Scanner {
    struct Fence { let marker: UInt8, count: Int, quoteDepth: Int, indent: Int }
    enum HTML { case untilBlank, until([UInt8]) }

    var cut: Int?
    var fence: Fence?
    var html: HTML?
    var definitions: [String] = []
    /// Column where the text of the latest list item starts, after its quote markers.
    private var listContent = 0
    private var listQuoteDepth = 0
    private var previousBlank = false
    private var paragraphOpen = false
    private var previousQuoteDepth = 0

    private static let space: UInt8 = 0x20, tab: UInt8 = 0x09, cr: UInt8 = 0x0D

    mutating func add(_ line: ArraySlice<UInt8>, at offset: Int, complete: Bool) {
        if let open = fence {
            var index = line.startIndex
            let depth = Self.quotes(line, &index, limit: open.quoteDepth)
            let (indent, after) = Self.indent(line, from: index)
            let blank = after == line.endIndex || line[after] == Self.cr
            if depth < open.quoteDepth || (!blank && indent < open.indent) {
                fence = nil
            } else {
                if indent - open.indent < 4, let run = Self.run(line, from: after), run.marker == open.marker, run.count >= open.count,
                   line[(after + run.count)...].allSatisfy(Self.isBlank) {
                    fence = nil
                }
                finish(blank: false, quoteDepth: depth, paragraph: false)
                return
            }
        }
        if let state = html {
            switch state {
            case .untilBlank:
                if line.allSatisfy(Self.isBlank) {
                    html = nil
                    finish(blank: true, quoteDepth: 0, paragraph: false)
                } else {
                    finish(blank: false, quoteDepth: 0, paragraph: false)
                }
            case .until(let end):
                if Self.contains(line, end) { html = nil }
                finish(blank: false, quoteDepth: 0, paragraph: false)
            }
            return
        }

        var index = line.startIndex
        let depth = Self.quotes(line, &index, limit: .max)
        if line[index...].allSatisfy(Self.isBlank) {
            finish(blank: depth == 0, quoteDepth: depth, paragraph: false)
            return
        }
        if depth != listQuoteDepth {
            listContent = 0
            listQuoteDepth = depth
        }
        var (indent, content) = Self.indent(line, from: index)
        let marker = Self.listMarker(line, at: content)
        if indent < listContent, marker == nil, previousBlank || Self.run(line, from: content) != nil { listContent = 0 }
        if complete, offset > 0, depth == 0, indent == 0 {
            let bulletWithText = marker?.isBullet == true && marker?.hasText == true
            if (previousBlank && marker == nil) || bulletWithText { cut = offset }
        }
        var container = indent >= listContent ? listContent : 0
        if let marker {
            listContent = indent + marker.width
            container = listContent
            (indent, content) = Self.indent(line, from: min(content + marker.width, line.endIndex))
            indent = container
            guard content < line.endIndex, line[content] != Self.cr else {
                finish(blank: false, quoteDepth: depth, paragraph: false)
                return
            }
        }
        let canDefine = !paragraphOpen || marker != nil || depth != previousQuoteDepth
        if let run = Self.run(line, from: content), indent - container < 4,
           run.marker == 0x7E || !line[(content + run.count)...].contains(0x60) {
            fence = Fence(marker: run.marker, count: run.count, quoteDepth: depth, indent: container)
            finish(blank: false, quoteDepth: depth, paragraph: false)
        } else if line[content] == 0x3C, let state = Self.htmlStart(line, from: content) {
            if case .until(let end) = state, Self.contains(line[(content + 1)...], end) {
                finish(blank: false, quoteDepth: depth, paragraph: false)
            } else {
                html = state
                finish(blank: false, quoteDepth: depth, paragraph: false)
            }
        } else if complete, canDefine, let definition = Self.definition(line, from: content) {
            if !definitions.contains(definition) { definitions.append(definition) }
            finish(blank: false, quoteDepth: depth, paragraph: false)
        } else {
            finish(blank: false, quoteDepth: depth, paragraph: line[content] != 0x23)
        }
    }

    private mutating func finish(blank: Bool, quoteDepth: Int, paragraph: Bool) {
        previousBlank = blank
        paragraphOpen = paragraph
        previousQuoteDepth = quoteDepth
    }

    private static func isBlank(_ byte: UInt8) -> Bool { byte == space || byte == tab || byte == cr }

    /// Skips up to `limit` quote markers ("> ", each after at most three spaces) and returns how many there were.
    private static func quotes(_ line: ArraySlice<UInt8>, _ index: inout Int, limit: Int) -> Int {
        var depth = 0
        while depth < limit {
            var probe = index, spaces = 0
            while probe < line.endIndex, line[probe] == space, spaces < 3 { probe += 1; spaces += 1 }
            guard probe < line.endIndex, line[probe] == 0x3E else { break }
            probe += 1
            if probe < line.endIndex, line[probe] == space { probe += 1 }
            index = probe
            depth += 1
        }
        return depth
    }

    private static func indent(_ line: ArraySlice<UInt8>, from index: Int) -> (Int, Int) {
        var columns = 0, index = index
        while index < line.endIndex, line[index] == space || line[index] == tab {
            columns += line[index] == tab ? 4 : 1
            index += 1
        }
        return (columns, index)
    }

    private static func run(_ line: ArraySlice<UInt8>, from index: Int) -> (marker: UInt8, count: Int)? {
        guard index < line.endIndex, line[index] == 0x60 || line[index] == 0x7E else { return nil }
        var end = index
        while end < line.endIndex, line[end] == line[index] { end += 1 }
        return end - index >= 3 ? (line[index], end - index) : nil
    }

    struct Marker { let width: Int, isBullet: Bool, hasText: Bool }

    /// A list marker and the spaces after it (one to four), or nil.
    private static func listMarker(_ line: ArraySlice<UInt8>, at index: Int) -> Marker? {
        guard index < line.endIndex else { return nil }
        var end = index
        let isBullet = line[index] == 0x2D || line[index] == 0x2A || line[index] == 0x2B
        if isBullet {
            end += 1
        } else {
            while end < line.endIndex, (0x30...0x39).contains(line[end]), end - index < 9 { end += 1 }
            guard end > index, end < line.endIndex, line[end] == 0x2E || line[end] == 0x29 else { return nil }
            end += 1
        }
        guard end == line.endIndex || isBlank(line[end]) else { return nil }
        var spaces = 0
        while end + spaces < line.endIndex, line[end + spaces] == space || line[end + spaces] == tab { spaces += 1 }
        let hasText = end + spaces < line.endIndex && line[end + spaces] != cr
        return Marker(width: end - index + (hasText ? (spaces > 4 ? 1 : spaces) : 1), isBullet: isBullet, hasText: hasText)
    }

    private static func lowercased(_ line: ArraySlice<UInt8>) -> [UInt8] {
        line.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 }
    }

    private static func contains(_ line: ArraySlice<UInt8>, _ needle: [UInt8]) -> Bool {
        let haystack = lowercased(line)
        guard haystack.count >= needle.count else { return false }
        return (0...(haystack.count - needle.count)).contains { haystack[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    private static func htmlStart(_ line: ArraySlice<UInt8>, from index: Int) -> Scanner.HTML? {
        let rest = lowercased(line[index...])
        func starts(_ prefix: String) -> Bool { rest.starts(with: Array(prefix.utf8)) }
        for tag in ["script", "pre", "style", "textarea"] where starts("<" + tag) {
            let after = rest.count > tag.count + 1 ? rest[tag.count + 1] : space
            if after == space || after == tab || after == 0x3E || after == cr { return .until(Array("</\(tag)>".utf8)) }
        }
        if starts("<!--") { return .until(Array("-->".utf8)) }
        if starts("<?") { return .until(Array("?>".utf8)) }
        if starts("<![cdata[") { return .until(Array("]]>".utf8)) }
        if starts("<!"), rest.count > 2, (0x61...0x7A).contains(rest[2]) { return .until([0x3E]) }
        if rest.count > 1, (0x61...0x7A).contains(rest[1]) || rest[1] == 0x2F { return .untilBlank }
        return nil
    }

    private static func definition(_ line: ArraySlice<UInt8>, from index: Int) -> String? {
        guard line[index] == 0x5B, let close = line[(index + 1)...].firstIndex(of: 0x5D), close > index + 1,
              close + 1 < line.endIndex, line[close + 1] == 0x3A else { return nil }
        var end = line.endIndex
        while end > close + 2, isBlank(line[end - 1]) { end -= 1 }
        guard line[(close + 2)..<end].contains(where: { !isBlank($0) }) else { return nil }
        return String(decoding: line[index..<end], as: UTF8.self)
    }
}

private struct Builder {
    typealias Inline = MarkdownDocument.Inline

    private struct Table {
        var columns: Int
        var header: [[Inline]] = []
        var rows: [[[Inline]]] = []
        var rowIdentity: Int?
    }

    private var blocks: [MarkdownDocument.Block] = []
    private var key: Int?
    private var components: [PresentationIntent.IntentType] = []
    private var inlines: [Inline] = []
    private var code = ""
    private var table: Table?
    private var seenListItems: Set<Int> = []

    mutating func add(_ text: String, intent: PresentationIntent?, inline: InlinePresentationIntent?, link: URL?) {
        let parts = intent?.components ?? []
        let tableIdentity = parts.first { if case .table = $0.kind { true } else { false } }?.identity
        let next = tableIdentity ?? parts.first?.identity ?? -1
        if next != key {
            flush()
            key = next
            components = parts
            if let tableIdentity, case .table(let columns) = parts.first(where: { $0.identity == tableIdentity })?.kind {
                table = Table(columns: columns.count)
            }
        }
        if case .codeBlock = parts.first?.kind {
            code += text
            return
        }
        let piece = Self.inline(text, inline: inline ?? [], link: link)
        if table != nil {
            addCell(piece, parts: parts)
        } else {
            Self.append(piece, to: &inlines)
        }
    }

    mutating func finish() -> [MarkdownDocument.Block] {
        flush()
        return blocks
    }

    private static func inline(_ text: String, inline: InlinePresentationIntent, link: URL?) -> Inline {
        if inline.contains(.lineBreak) { return .lineBreak }
        if inline.contains(.softBreak) { return .text(" ", []) }
        if let link { return .link(text, url: link.absoluteString) }
        var style: MarkdownDocument.Style = []
        if inline.contains(.emphasized) { style.insert(.emphasis) }
        if inline.contains(.stronglyEmphasized) { style.insert(.strong) }
        if inline.contains(.strikethrough) { style.insert(.strikethrough) }
        if inline.contains(.code) { style.insert(.code) }
        return .text(text, style)
    }

    private static func append(_ piece: Inline, to inlines: inout [Inline]) {
        if case .text(let text, let style) = piece, case .text(let previous, let previousStyle)? = inlines.last, style == previousStyle {
            inlines[inlines.count - 1] = .text(previous + text, style)
        } else {
            inlines.append(piece)
        }
    }

    private mutating func addCell(_ piece: Inline, parts: [PresentationIntent.IntentType]) {
        guard var current = table else { return }
        var column = 0
        var isHeader = false
        var rowIdentity: Int?
        for part in parts {
            switch part.kind {
            case .tableCell(let index): column = index
            case .tableHeaderRow:
                isHeader = true
                rowIdentity = part.identity
            case .tableRow: rowIdentity = part.identity
            default: break
            }
        }
        if !isHeader, rowIdentity != current.rowIdentity {
            current.rows.append([])
            current.rowIdentity = rowIdentity
        }
        func put(_ cells: inout [[Inline]]) {
            while cells.count <= column { cells.append([]) }
            Self.append(piece, to: &cells[column])
        }
        if isHeader { put(&current.header) } else { put(&current.rows[current.rows.count - 1]) }
        table = current
    }

    private mutating func flush() {
        defer {
            inlines = []
            code = ""
            table = nil
            components = []
        }
        let quoteDepth = components.filter { $0.kind == .blockQuote }.count
        if let table {
            let columns = max(table.columns, table.header.count)
            func filled(_ cells: [[Inline]]) -> [[Inline]] { cells + Array(repeating: [], count: max(0, columns - cells.count)) }
            blocks.append(MarkdownDocument.Block(kind: .table(header: filled(table.header), rows: table.rows.map(filled)),
                                                 inlines: [], quoteDepth: quoteDepth))
            return
        }
        guard let innermost = components.first?.kind else {
            if !inlines.isEmpty { blocks.append(MarkdownDocument.Block(kind: .paragraph, inlines: inlines, quoteDepth: 0)) }
            return
        }
        let kind: MarkdownDocument.Kind
        switch innermost {
        case .codeBlock(let hint):
            let text = code.hasSuffix("\n") ? String(code.dropLast()) : code
            kind = .code(language: hint.flatMap { $0.isEmpty ? nil : $0 }, text: text)
        case .header(let level): kind = .heading(level)
        case .thematicBreak: kind = .rule
        default: kind = listKind() ?? .paragraph
        }
        blocks.append(MarkdownDocument.Block(kind: kind, inlines: kind == .rule ? [] : inlines, quoteDepth: quoteDepth))
    }

    /// The nearest list item, its depth among list items, and the marker of its list; nil outside a list.
    private mutating func listKind() -> MarkdownDocument.Kind? {
        guard let index = components.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
              case .listItem(let ordinal) = components[index].kind else { return nil }
        let depth = components[(index + 1)...].filter { if case .listItem = $0.kind { true } else { false } }.count
        let item = components[index].identity
        guard seenListItems.insert(item).inserted else { return .listItem(depth: depth, marker: "") }
        let ordered = components[(index + 1)...].first { $0.kind == .orderedList || $0.kind == .unorderedList }?.kind == .orderedList
        return .listItem(depth: depth, marker: ordered ? "\(ordinal)." : "\u{2022}")
    }
}
