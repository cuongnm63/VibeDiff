import Foundation
internal import CTreeSitter

public enum Language: Sendable, CaseIterable {
    case javascript, typescript, tsx, css, scss, json

    public init?(path: String) {
        let name = (path as NSString).lastPathComponent.lowercased()
        // They are JSON, also without saying so.
        if [".babelrc", ".eslintrc", ".prettierrc", ".stylelintrc", ".swcrc", ".lintstagedrc", "composer.lock"].contains(name) { self = .json; return }
        switch (name as NSString).pathExtension {
        case "js", "jsx", "mjs", "cjs": self = .javascript
        case "ts", "mts", "cts": self = .typescript
        case "tsx": self = .tsx
        case "css": self = .css
        case "scss": self = .scss
        case "json", "jsonc", "json5", "webmanifest", "code-workspace": self = .json
        default: return nil
        }
    }
}

extension Language {
    /// The language named after a code fence's opening backticks; nil for one VibeDiff does not color.
    public init?(markdownHint: String) {
        let word = markdownHint.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        switch word.lowercased() {
        case "js", "javascript", "jsx", "mjs", "cjs": self = .javascript
        case "ts", "typescript", "mts", "cts": self = .typescript
        case "tsx": self = .tsx
        case "css": self = .css
        case "scss": self = .scss
        case "json", "jsonc": self = .json
        default: return nil
        }
    }
}

public enum TokenKind: UInt8, Sendable {
    case keyword = 1, string, number, comment, function, type
    case property, constant, tag, attribute, variable, `operator`, punctuation
}

extension TokenKind {
    /// Kinds that are drawn in the normal text color.
    public var isPlain: Bool { self == .variable || self == .operator || self == .punctuation }
}

public struct TokenSpan: Equatable, Sendable {
    public let utf16Range: Range<Int>
    public let kind: TokenKind

    public init(utf16Range: Range<Int>, kind: TokenKind) {
        self.utf16Range = utf16Range
        self.kind = kind
    }
}

/// The syntax tree of one version of a file. Queries lock the tree, so it can be shared between threads.
public final class SyntaxTree: @unchecked Sendable {
    /// Larger files stay plain: the tree costs about as much memory as the text again, several times over.
    public static let byteLimit = 524_288
    static let maxLineLength = 2000

    let text: TextLines
    let language: Language
    private let query: HighlightQuery
    private let tree: OpaquePointer
    private let cursor: OpaquePointer
    private let lock = NSLock()
    private var knownOutline: CodeOutline?

    /// Compiles every language's highlight query, once: the first compile takes tens of milliseconds.
    public static func prepareQueries() {
        for language in Language.allCases { _ = HighlightQuery.shared(for: language) }
    }

    /// Returns nil for a file over `byteLimit`, or when the surrounding task is cancelled while parsing.
    public init?(_ lines: TextLines, language: Language) {
        guard lines.text.utf8.count <= Self.byteLimit, let query = HighlightQuery.shared(for: language),
              let tree = Self.parse(lines, language: language) else { return nil }
        text = lines
        self.language = language
        self.query = query
        self.tree = tree
        cursor = ts_query_cursor_new()
    }

    /// Parses only what `edit` can have changed; `lines` is the text after it.
    public init?(_ lines: TextLines, after edit: TextEdit, in previous: SyntaxTree) {
        guard lines.text.utf8.count <= Self.byteLimit else { return nil }
        let end = edit.range.lowerBound + edit.text.utf8.count
        func point(_ offset: Int, in text: TextLines) -> TSPoint {
            guard text.count > 0 else { return TSPoint(row: 0, column: 0) }
            // Behind the last line break a line begins that `TextLines` does not count.
            if offset == text.text.utf8.count, text.text.utf8.last == 0x0A { return TSPoint(row: UInt32(text.count), column: 0) }
            let line = text.line(ofUTF8: offset)
            return TSPoint(row: UInt32(line), column: UInt32(offset - text.byteOffset(ofLine: line)))
        }
        var change = TSInputEdit(start_byte: UInt32(edit.range.lowerBound), old_end_byte: UInt32(edit.range.upperBound), new_end_byte: UInt32(end),
                                 start_point: point(edit.range.lowerBound, in: previous.text), old_end_point: point(edit.range.upperBound, in: previous.text), new_end_point: point(end, in: lines))
        let made = previous.withCopy { old in
            ts_tree_edit(old, &change)
            return Self.parse(lines, language: previous.language, old: old)
        }
        guard let made else { return nil }
        (text, language, query, tree) = (lines, previous.language, previous.query, made)
        cursor = ts_query_cursor_new()
    }

    deinit {
        ts_tree_delete(tree)
        ts_query_cursor_delete(cursor)
    }

    /// Worked out when it is first asked for.
    public var outline: CodeOutline {
        if let known = lock.withLock({ knownOutline }) { return known }
        let made = CodeOutline(self)
        lock.withLock { knownOutline = made }
        return made
    }

    /// Walking a tree needs no lock on a copy, which shares its memory.
    func withCopy<Result>(_ body: (OpaquePointer) -> Result) -> Result {
        let copy = lock.withLock { ts_tree_copy(tree)! }
        defer { ts_tree_delete(copy) }
        return body(copy)
    }

    private struct Source {
        let base: UnsafePointer<CChar>
        let count: Int
    }

    private static func parse(_ lines: TextLines, language: Language, old: OpaquePointer? = nil) -> OpaquePointer? {
        guard let parser = ts_parser_new() else { return nil }
        defer { ts_parser_delete(parser) }
        guard ts_parser_set_language(parser, HighlightQuery.grammar(language)) else { return nil }
        return lines.withBytes { bytes in
            let base = UnsafeRawPointer(bytes.baseAddress ?? UnsafePointer(bitPattern: 1)!).assumingMemoryBound(to: CChar.self)
            var source = Source(base: base, count: bytes.count)
            return withUnsafeMutablePointer(to: &source) { payload in
                let input = TSInput(payload: payload, read: { payload, offset, _, bytesRead in
                    let source = payload!.assumingMemoryBound(to: Source.self).pointee
                    let start = min(Int(offset), source.count)
                    bytesRead!.pointee = UInt32(source.count - start)
                    return source.base + start
                }, encoding: TSInputEncodingUTF8, decode: nil)
                let options = TSParseOptions(payload: nil, progress_callback: { _ in Task.isCancelled })
                return ts_parser_parse_with_options(parser, old, input, options)
            }
        }
    }

    /// One array per requested line; lines past the end of the file are empty. Spans are sorted, inside the
    /// line and never overlap; the narrowest capture wins, and between equal ones the later pattern.
    public func spans(in lines: Range<Int>) -> [[TokenSpan]] {
        var result = [[TokenSpan]](repeating: [], count: max(0, lines.count))
        let lower = max(0, lines.lowerBound)
        let range = lower..<max(lower, min(lines.upperBound, text.count))
        guard !range.isEmpty else { return result }
        // A line that is not colored ends a group, so the query never walks its bytes.
        var groups: [Range<Int>] = []
        for line in range where isColored(line) {
            if let last = groups.last, last.upperBound == line { groups[groups.count - 1] = last.lowerBound..<(line + 1) } else { groups.append(line..<(line + 1)) }
        }
        for group in groups {
            let start = text.byteRange(ofLine: group.lowerBound).lowerBound
            let end = text.byteRange(ofLine: group.upperBound - 1).upperBound
            let kinds = paint(bytes: start..<end)
            text.withBytes { bytes in
                for line in group {
                    result[line - lines.lowerBound] = Self.spans(of: bytes, text.byteRange(ofLine: line), kinds: kinds, base: start)
                }
            }
        }
        return result
    }

    private func isColored(_ line: Int) -> Bool {
        let bytes = text.byteRange(ofLine: line)
        return bytes.count <= Self.maxLineLength || text[line].utf16.count <= Self.maxLineLength
    }

    /// One kind per byte of the range, 0 where nothing is colored.
    private func paint(bytes range: Range<Int>) -> [UInt8] {
        struct Hit { let start: Int, end: Int, size: Int, pattern: UInt16, kind: UInt8 }
        var hits: [Hit] = []
        lock.lock()
        ts_query_cursor_set_byte_range(cursor, UInt32(range.lowerBound), UInt32(range.upperBound))
        ts_query_cursor_exec(cursor, query.query, ts_tree_root_node(tree))
        var match = TSQueryMatch()
        text.withBytes { bytes in
            while ts_query_cursor_next_match(cursor, &match) {
                let captures = UnsafeBufferPointer(start: match.captures, count: Int(match.capture_count))
                guard query.accepts(pattern: Int(match.pattern_index), captures: captures, in: bytes) else { continue }
                for capture in captures {
                    guard let kind = query.kinds[Int(capture.index)] else { continue }
                    let nodeStart = Int(ts_node_start_byte(capture.node))
                    let nodeEnd = Int(ts_node_end_byte(capture.node))
                    let start = max(range.lowerBound, nodeStart)
                    let end = min(range.upperBound, nodeEnd)
                    // The size is that of the whole node, so a clipped comment still ranks as a wide one.
                    if start < end {
                        hits.append(Hit(start: start, end: end, size: nodeEnd - nodeStart, pattern: match.pattern_index, kind: kind.rawValue))
                    }
                }
            }
        }
        lock.unlock()
        hits.sort { ($0.size, $1.pattern) > ($1.size, $0.pattern) }
        var kinds = [UInt8](repeating: 0, count: range.count)
        for hit in hits {
            for index in (hit.start - range.lowerBound)..<(hit.end - range.lowerBound) { kinds[index] = hit.kind }
        }
        return kinds
    }

    private static func spans(of bytes: UnsafeBufferPointer<UInt8>, _ line: Range<Int>, kinds: [UInt8], base: Int) -> [TokenSpan] {
        var spans: [TokenSpan] = []
        var units = 0
        var open: (kind: TokenKind, from: Int)?
        func close(at end: Int) {
            if let current = open { spans.append(TokenSpan(utf16Range: current.from..<end, kind: current.kind)) }
            open = nil
        }
        for index in line {
            let byte = bytes[index]
            if byte & 0xC0 != 0x80 {
                var kind = TokenKind(rawValue: kinds[index - base])
                // Blanks between plain tokens are not colored: they would only glue the spans together.
                if byte == 0x20 || byte == 0x09, let plain = kind, plain.isPlain { kind = nil }
                if open?.kind != kind { close(at: units) }
                if open == nil, let kind { open = (kind, units) }
            }
            // A four-byte scalar is a surrogate pair, a continuation byte adds nothing.
            units += byte >= 0xF0 ? 2 : (byte & 0xC0 == 0x80 ? 0 : 1)
        }
        close(at: units)
        return spans
    }
}

extension TextLines {
    // `text` is made contiguous in `init`, so the closure always runs.
    func withBytes<Result>(_ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
        text.utf8.withContiguousStorageIfAvailable(body) ?? [UInt8](text.utf8).withUnsafeBufferPointer(body)
    }
}
