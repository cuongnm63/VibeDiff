import Foundation
internal import CTreeSitter

/// A place in a file. Both from 0, the offset in UTF-16 units of the line.
public struct CodePoint: Comparable, Sendable {
    public let line: Int, utf16Offset: Int
    public init(line: Int, utf16Offset: Int) { (self.line, self.utf16Offset) = (line, utf16Offset) }
    public static func < (a: CodePoint, b: CodePoint) -> Bool { (a.line, a.utf16Offset) < (b.line, b.utf16Offset) }
}

extension TextLines {
    func byte(at point: CodePoint) -> Int {
        guard point.line < count else { return text.utf8.count }
        let content = self[point.line]
        let index = content.utf16.index(content.startIndex, offsetBy: min(max(0, point.utf16Offset), content.utf16.count))
        return byteOffset(ofLine: point.line) + content.utf8.distance(from: content.startIndex, to: index)
    }

    func point(at byte: Int) -> CodePoint {
        var low = 0, high = max(0, count - 1)
        while low < high {
            let middle = (low + high + 1) / 2
            if byteOffset(ofLine: middle) <= byte { low = middle } else { high = middle - 1 }
        }
        guard low < count else { return CodePoint(line: 0, utf16Offset: 0) }
        let content = self[low], distance = min(byte - byteOffset(ofLine: low), content.utf8.count)
        return CodePoint(line: low, utf16Offset: content.utf16.distance(from: content.startIndex, to: content.utf8.index(content.startIndex, offsetBy: distance)))
    }

    /// The word around or before a place; nil when there is none.
    public func word(at point: CodePoint) -> Range<CodePoint>? {
        guard point.line < count else { return nil }
        let content = self[point.line]
        for offset in [point.utf16Offset, point.utf16Offset - 1] where offset >= 0 && offset < content.utf16.count {
            let range = TextWords.range(in: content, containing: offset), start = content.utf16.index(content.startIndex, offsetBy: range.lowerBound)
            if content[start...].first.map(TextWords.isWord) == true { return CodePoint(line: point.line, utf16Offset: range.lowerBound)..<CodePoint(line: point.line, utf16Offset: range.upperBound) }
        }
        return nil
    }

    /// What Extend Selection takes next: the word, then ever larger pieces of code, or of text when there is no tree.
    public func extending(_ range: Range<CodePoint>, _ tree: SyntaxTree?) -> Range<CodePoint>? {
        guard range.isEmpty else { return tree.map { $0.enclosing(range) } ?? enclosing(range) }
        if let word = word(at: range.lowerBound) { return word }
        // Before or behind everything on a line, that line is meant.
        if let line = trimmed(line: range.lowerBound.line), range.lowerBound <= line.lowerBound || range.lowerBound >= line.upperBound {
            if self[line.lowerBound.line].contains(where: TextWords.isWord) { return line }
            return tree.map { $0.enclosing(line) } ?? line
        }
        return tree.map { $0.enclosing(range) } ?? enclosing(range)
    }

    private func trimmed(line: Int) -> Range<CodePoint>? {
        guard line < count else { return nil }
        let units = Array(self[line].utf16)
        guard let first = units.firstIndex(where: { !Self.isSpace($0) }), let last = units.lastIndex(where: { !Self.isSpace($0) }) else { return nil }
        return CodePoint(line: line, utf16Offset: first)..<CodePoint(line: line, utf16Offset: last + 1)
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0x0D }

    /// For text without a syntax: what is between spaces, quotes or brackets, the line, its paragraph, the lines that are indented as much, those with the line above them, then everything.
    public func enclosing(_ range: Range<CodePoint>) -> Range<CodePoint>? {
        guard count > 0, range.upperBound.line < count else { return nil }
        let first = range.lowerBound.line, last = range.upperBound.line
        func isLarger(_ found: Range<CodePoint>) -> Bool { found != range && found.lowerBound <= range.lowerBound && found.upperBound >= range.upperBound }
        if first == last {
            let offsets = range.lowerBound.utf16Offset..<range.upperBound.utf16Offset
            for found in TextPieces.around(offsets, in: Array(self[first].utf16)) {
                let piece = CodePoint(line: first, utf16Offset: found.lowerBound)..<CodePoint(line: first, utf16Offset: found.upperBound)
                if isLarger(piece) { return piece }
            }
        }
        func lines(_ from: Int, _ to: Int) -> Range<CodePoint>? {
            guard let start = trimmed(line: from), let end = trimmed(line: to) else { return nil }
            return start.lowerBound..<end.upperBound
        }
        func indent(_ line: Int) -> Int? { trimmed(line: line)?.lowerBound.utf16Offset }
        let whole = CodePoint(line: 0, utf16Offset: 0)..<CodePoint(line: count - 1, utf16Offset: self[count - 1].utf16.count)
        if var least = (first...last).compactMap(indent).min() {
            var (top, bottom) = (first, last)
            if let found = lines(top, bottom), isLarger(found) { return found }
            /// Over all lines that are indented this much, also over blank ones if `blank`; never ends with one.
            func grow(_ blank: Bool) {
                for step in [-1, 1] {
                    var line = (step < 0 ? top : bottom) + step
                    while line >= 0, line < count {
                        if let own = indent(line) {
                            guard own >= least else { break }
                            if step < 0 { top = line } else { bottom = line }
                        } else if !blank { break }
                        line += step
                    }
                }
            }
            while true {
                for blank in [false, true] {
                    grow(blank)
                    if let found = lines(top, bottom), isLarger(found) { return found }
                }
                guard least > 0, let above = (0..<top).last(where: { indent($0).map { $0 < least } ?? false }) else { break }
                top = above
                least = indent(above)!
                if let found = lines(top, bottom), isLarger(found) { return found }
            }
        } else {
            let blank = CodePoint(line: first, utf16Offset: 0)..<CodePoint(line: last, utf16Offset: self[last].utf16.count)
            if isLarger(blank) { return blank }
        }
        return isLarger(whole) ? whole : nil
    }
}

/// Pieces of one line of text, from small to large, in UTF-16 units.
enum TextPieces {
    private static let closing: [UInt16: UInt16] = [0x28: 0x29, 0x5B: 0x5D, 0x7B: 0x7D]

    /// With the hyphens of `items-center`, then up to the spaces.
    static func run(_ range: Range<Int>, in units: [UInt16]) -> [Range<Int>] {
        guard range.lowerBound >= 0, range.upperBound <= units.count else { return [] }
        func grow(_ holds: (UInt16) -> Bool) -> Range<Int> {
            var (start, end) = (range.lowerBound, range.upperBound)
            while start > 0, holds(units[start - 1]) { start -= 1 }
            while end < units.count, holds(units[end]) { end += 1 }
            return start..<end
        }
        func isWord(_ unit: UInt16) -> Bool { unit > 0x7F || unit == 0x24 || unit == 0x5F || (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) }
        func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || (0x09...0x0D).contains(unit) }
        guard !range.isEmpty, !units[range].contains(where: isSpace) else { return [] }
        var hyphens = grow { isWord($0) || $0 == 0x2D }, words = grow { !isSpace($0) }
        while hyphens.lowerBound < range.lowerBound, units[hyphens.lowerBound] == 0x2D { hyphens = hyphens.lowerBound + 1..<hyphens.upperBound }
        while hyphens.upperBound > range.upperBound, units[hyphens.upperBound - 1] == 0x2D { hyphens = hyphens.lowerBound..<hyphens.upperBound - 1 }
        // What belongs to the sentence around it.
        while words.lowerBound < range.lowerBound, "([{\"'`<".utf16.contains(units[words.lowerBound]) { words = words.lowerBound + 1..<words.upperBound }
        while words.upperBound > range.upperBound, ".,;:!?)]}\"'`>".utf16.contains(units[words.upperBound - 1]) { words = words.lowerBound..<words.upperBound - 1 }
        return [hyphens, words]
    }

    static func around(_ range: Range<Int>, in units: [UInt16]) -> [Range<Int>] {
        guard range.lowerBound >= 0, range.upperBound <= units.count else { return [] }
        var pairs: [Range<Int>] = [], open: [(at: Int, close: UInt16)] = [], quote: (at: Int, unit: UInt16)?
        for (index, unit) in units.enumerated() {
            if let started = quote {
                if unit == started.unit, index == 0 || units[index - 1] != 0x5C {
                    pairs.append(started.at..<index + 1)
                    quote = nil
                }
            } else if unit == 0x22 || unit == 0x60 || (unit == 0x27 && (index == 0 || units[index - 1] <= 0x40)) {
                // Not the apostrophe of "it's".
                quote = (index, unit)
            } else if let close = closing[unit] {
                open.append((index, close))
            } else if let match = open.lastIndex(where: { $0.close == unit }) {
                pairs.append(open[match].at..<index + 1)
                open.removeSubrange(match...)
            }
        }
        let found = pairs.filter { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound }.sorted { $0.count < $1.count }
        let nested = found.flatMap { [$0.lowerBound + 1..<$0.upperBound - 1, $0] }
        let inner = nested.first { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound }
        return run(range, in: units).filter { piece in inner.map { $0.lowerBound <= piece.lowerBound && $0.upperBound >= piece.upperBound } ?? true } + nested
    }
}

extension SyntaxTree {
    /// Nodes that are text, in which there is no smaller node.
    private static let texts: Set<String> = ["string_fragment", "string_content", "string_value", "comment", "js_comment", "jsx_text", "html_character_reference"]
    /// Nodes that hold lines of code, one below the other.
    private static let lists: Set<String> = ["program", "document", "stylesheet", "statement_block", "class_body", "object", "array", "object_type", "interface_body", "enum_body", "switch_body", "switch_case", "switch_default",
                                             "jsx_element", "jsx_fragment", "block", "named_imports", "export_clause", "object_pattern", "arguments", "formal_parameters", "jsx_opening_element", "jsx_self_closing_element", "union_type"]

    /// The next larger piece of code: a part of a text, what is between brackets, quotes or tags before them, the lines up to the next blank one, the expression, the statement, the function around it, and so on.
    public func enclosing(_ range: Range<CodePoint>) -> Range<CodePoint>? {
        guard text.count > 0 else { return nil }
        let wanted = text.byte(at: range.lowerBound)..<text.byte(at: range.upperBound)
        // The line break at the end of the file cannot be selected.
        let end = text.byteRange(ofLine: text.count - 1).upperBound
        func isLarger(_ found: Range<Int>) -> Bool { found.lowerBound <= wanted.lowerBound && found.upperBound >= wanted.upperBound && found.count > wanted.count }
        let found = withCopy { tree -> Range<Int>? in
            text.withBytes { bytes in
                var node = ts_node_descendant_for_byte_range(ts_tree_root_node(tree), UInt32(wanted.lowerBound), UInt32(wanted.upperBound))
                // Between two brackets, not one of them.
                while wanted.isEmpty, !ts_node_is_null(node), !ts_node_is_named(node) { node = ts_node_parent(node) }
                while !ts_node_is_null(node) {
                    for piece in Self.pieces(of: node, around: wanted, bytes) {
                        let piece = min(piece.lowerBound, end)..<min(piece.upperBound, end)
                        if isLarger(piece) { return piece }
                    }
                    node = ts_node_parent(node)
                }
                return isLarger(0..<end) ? 0..<end : nil
            }
        }
        return found.map { text.point(at: $0.lowerBound)..<text.point(at: $0.upperBound) }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }

    private static func trimmed(_ range: Range<Int>, _ bytes: UnsafeBufferPointer<UInt8>) -> Range<Int> {
        var (start, end) = (range.lowerBound, min(range.upperBound, bytes.count))
        while start < end, isSpace(bytes[start]) { start += 1 }
        while end > start, isSpace(bytes[end - 1]) { end -= 1 }
        return start..<max(start, end)
    }

    /// From small to large, the node itself last.
    private static func pieces(of node: TSNode, around wanted: Range<Int>, _ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        let type = String(cString: ts_node_type(node))
        if texts.contains(type) { return parts(ofText: node.bytes, around: wanted, bytes) + [trimmed(node.bytes, bytes)] }
        let children = children(of: node)
        return (lists.contains(type) ? groups(items(of: type, children, bytes), around: wanted, bytes) : []) + [inside(type, children, bytes)].compactMap(\.self) + [node.bytes]
    }

    private static func parts(ofText text: Range<Int>, around wanted: Range<Int>, _ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        guard !wanted.isEmpty, text.lowerBound <= wanted.lowerBound, text.upperBound >= wanted.upperBound, !bytes[wanted].contains(0x0A) else { return [] }
        var (start, end) = (wanted.lowerBound, wanted.upperBound)
        while start > text.lowerBound, bytes[start - 1] != 0x0A { start -= 1 }
        while end < text.upperBound, bytes[end] != 0x0A { end += 1 }
        // Bytes above 0x7F are letters for `run`, so a character is never cut.
        let runs = TextPieces.run(wanted.lowerBound - start..<wanted.upperBound - start, in: bytes[start..<end].map(UInt16.init)).map { $0.lowerBound + start..<$0.upperBound + start }
        // The line without what makes it a comment.
        var line = trimmed(start..<end, bytes)
        while line.lowerBound < wanted.lowerBound, bytes[line.lowerBound] == 0x2F || bytes[line.lowerBound] == 0x2A { line = line.lowerBound + 1..<line.upperBound }
        if line.count >= 2, bytes[line.upperBound - 1] == 0x2F, bytes[line.upperBound - 2] == 0x2A, line.upperBound - 2 >= wanted.upperBound { line = line.lowerBound..<line.upperBound - 2 }
        return runs + [trimmed(line, bytes)]
    }

    private static func children(of node: TSNode) -> [TSNode] {
        var cursor = ts_tree_cursor_new(node), found: [TSNode] = []
        defer { ts_tree_cursor_delete(&cursor) }
        guard ts_tree_cursor_goto_first_child(&cursor) else { return [] }
        repeat { found.append(ts_tree_cursor_current_node(&cursor)) } while ts_tree_cursor_goto_next_sibling(&cursor)
        return found
    }

    /// Without the tags, the name of a tag, and what a `case` is for.
    private static func items(of type: String, _ children: [TSNode], _ bytes: UnsafeBufferPointer<UInt8>) -> [TSNode] {
        switch type {
        case "jsx_element": children.dropFirst().dropLast()
        case "jsx_opening_element", "jsx_self_closing_element": Array(children.drop { !ts_node_is_named($0) }.dropFirst())
        case "switch_case": Array(children.drop { ts_node_is_named($0) || bytes[$0.bytes.lowerBound] != 0x3A })
        default: children
        }
    }

    /// The comments below each other, then all lines without a blank one between them.
    private static func groups(_ all: [TSNode], around wanted: Range<Int>, _ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        let children = all.filter { ts_node_is_named($0) && !trimmed($0.bytes, bytes).isEmpty }
        guard let first = children.lastIndex(where: { $0.bytes.lowerBound <= wanted.lowerBound }), let last = children.firstIndex(where: { $0.bytes.upperBound >= wanted.upperBound }), first <= last,
              children[first].bytes.upperBound > wanted.lowerBound else { return [] }
        func isComment(_ index: Int) -> Bool { String(cString: ts_node_type(children[index])).hasSuffix("comment") }
        func areNeighbours(_ index: Int) -> Bool {
            let gap = children[index].bytes.upperBound..<children[index + 1].bytes.lowerBound
            // Text between tags has its line breaks inside.
            let before = trimmed(children[index].bytes, bytes).upperBound, after = trimmed(children[index + 1].bytes, bytes).lowerBound
            return gap.lowerBound <= gap.upperBound && before <= after && bytes[before..<after].count { $0 == 0x0A } == 1
        }
        func grown(_ holds: (Int) -> Bool) -> Range<Int> {
            var (from, to) = (first, last)
            while from > 0, holds(from - 1), areNeighbours(from - 1) { from -= 1 }
            while to + 1 < children.count, holds(to + 1), areNeighbours(to) { to += 1 }
            return trimmed(children[from].bytes, bytes).lowerBound..<trimmed(children[to].bytes, bytes).upperBound
        }
        return ((first...last).allSatisfy(isComment) ? [grown(isComment)] : []) + [grown { _ in true }]
    }

    /// Between the brackets, quotes or tags of a node, or behind its colon, without the spaces next to them.
    private static func inside(_ type: String, _ children: [TSNode], _ bytes: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        guard children.count >= 2, let first = children.first, let last = children.last else { return nil }
        var found: Range<Int>?
        switch type {
        case "switch_case", "switch_default", "declaration":
            guard let colon = children.firstIndex(where: { !ts_node_is_named($0) && bytes[$0.bytes.lowerBound] == 0x3A }), colon + 1 < children.count else { return nil }
            let isEnded = !ts_node_is_named(last) && bytes[last.bytes.lowerBound] == 0x3B
            found = children[colon].bytes.upperBound..<(isEnded ? last.bytes.lowerBound : last.bytes.upperBound)
        case "jsx_element", "type_arguments", "type_parameters":
            found = first.bytes.upperBound..<last.bytes.lowerBound
        default:
            guard !ts_node_is_named(first), !ts_node_is_named(last), first.bytes.count <= 2, let open = bytes[first.bytes].last, "{([`\"'".utf8.contains(open) else { return nil }
            found = first.bytes.upperBound..<last.bytes.lowerBound
        }
        return found.map { trimmed($0, bytes) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
