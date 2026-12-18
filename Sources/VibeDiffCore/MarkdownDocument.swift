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
    /// Where streamed markdown can be cut, so that the text before it parses alone as it does in the whole document:
    /// the start of a complete line after a blank line, outside a code fence, that can neither continue a list
    /// (indented, or a list marker) nor be part of an HTML block. Text that may hold an HTML block is not cut after it.
    public struct Split: Equatable, Sendable {
        /// UTF-8 offset of the last cut in the text; nil when there is none.
        public let offset: Int?
        /// False when the text has a link reference definition, which reaches across the whole document.
        public let allowed: Bool
        /// The text ends inside a fenced code block.
        public let fenceOpenAtEnd: Bool

        public init(_ text: Substring) {
            var offset: Int?
            var allowed = true
            var fence: (marker: UInt8, count: Int)?
            var previousBlank = false
            var seenHTML = false
            let bytes = Array(text.utf8)
            var start = 0
            while start < bytes.count {
                let newline = bytes[start...].firstIndex(of: 0x0A)
                let end = newline ?? bytes.count
                let line = bytes[start..<end]
                let shape = Self.shape(line)
                if let open = fence {
                    if let run = shape.fence, run.marker == open.marker, run.count >= open.count, run.closesFence { fence = nil }
                } else if let run = shape.fence {
                    if newline != nil, previousBlank, shape.indent == 0, !seenHTML, start > 0 { offset = start }
                    fence = (run.marker, run.count)
                } else {
                    if shape.isReference { allowed = false }
                    if shape.isHTML { seenHTML = true }
                    if newline != nil, previousBlank, !shape.isBlank, shape.indent == 0, !shape.isListMarker, !shape.isHTML, !seenHTML,
                       start > 0 {
                        offset = start
                    }
                }
                previousBlank = fence == nil && shape.isBlank
                start = end + 1
            }
            self.offset = offset
            self.allowed = allowed
            fenceOpenAtEnd = fence != nil
        }

        private struct Shape {
            var isBlank = false, indent = 0, isListMarker = false, isHTML = false, isReference = false
            var fence: (marker: UInt8, count: Int, closesFence: Bool)?
        }

        private static func shape(_ line: ArraySlice<UInt8>) -> Shape {
            var shape = Shape()
            var index = line.startIndex
            while index < line.endIndex, line[index] == 0x20 || line[index] == 0x09 {
                shape.indent += line[index] == 0x09 ? 4 : 1
                index += 1
            }
            guard index < line.endIndex, line[index] != 0x0D else {
                shape.isBlank = true
                return shape
            }
            // Four spaces make indented code or a list's continuation; neither starts a fence, a list or HTML.
            guard shape.indent < 4 else { return shape }
            let first = line[index]
            func spaceOrEnd(_ at: Int) -> Bool { at >= line.endIndex || line[at] == 0x20 || line[at] == 0x09 || line[at] == 0x0D }
            switch first {
            case 0x60, 0x7E:
                var end = index
                while end < line.endIndex, line[end] == first { end += 1 }
                if end - index >= 3 {
                    let rest = line[end...]
                    let closes = rest.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
                    if first == 0x7E || !rest.contains(0x60) { shape.fence = (first, end - index, closes) }
                }
            case 0x2D, 0x2A, 0x2B:
                shape.isListMarker = spaceOrEnd(index + 1)
            case 0x30...0x39:
                var end = index
                while end < line.endIndex, (0x30...0x39).contains(line[end]) { end += 1 }
                shape.isListMarker = end - index <= 9 && end < line.endIndex && (line[end] == 0x2E || line[end] == 0x29) && spaceOrEnd(end + 1)
            case 0x3C:
                shape.isHTML = true
            case 0x5B:
                if let close = line[index...].firstIndex(of: 0x5D), close + 1 < line.endIndex, line[close + 1] == 0x3A { shape.isReference = true }
            default:
                break
            }
            return shape
        }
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
