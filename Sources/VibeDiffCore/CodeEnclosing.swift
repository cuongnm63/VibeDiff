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

    /// For text without a syntax: the line, then everything.
    public func enclosing(_ range: Range<CodePoint>) -> Range<CodePoint>? {
        guard count > 0 else { return nil }
        let last = range.upperBound.line, whole = CodePoint(line: 0, utf16Offset: 0)..<CodePoint(line: count - 1, utf16Offset: self[count - 1].utf16.count)
        let lines = CodePoint(line: range.lowerBound.line, utf16Offset: 0)..<CodePoint(line: last, utf16Offset: last < count ? self[last].utf16.count : 0)
        return lines != range && !lines.isEmpty ? lines : whole != range ? whole : nil
    }
}

extension SyntaxTree {
    /// The next larger piece of code: what is between brackets or quotes before them, then the expression, the statement, the function around it, and so on.
    public func enclosing(_ range: Range<CodePoint>) -> Range<CodePoint>? {
        guard text.count > 0 else { return nil }
        let wanted = text.byte(at: range.lowerBound)..<text.byte(at: range.upperBound)
        // The line break at the end of the file cannot be selected.
        let end = text.byteRange(ofLine: text.count - 1).upperBound
        func clipped(_ found: Range<Int>) -> Range<Int> { min(found.lowerBound, end)..<min(found.upperBound, end) }
        func isLarger(_ found: Range<Int>) -> Bool { found.lowerBound <= wanted.lowerBound && found.upperBound >= wanted.upperBound && found.count > wanted.count }
        let found = withCopy { tree -> Range<Int>? in
            text.withBytes { bytes in
                let root = ts_tree_root_node(tree)
                var node = ts_node_descendant_for_byte_range(root, UInt32(wanted.lowerBound), UInt32(wanted.upperBound))
                while !ts_node_is_null(node) {
                    if let inner = Self.inside(node, bytes), isLarger(inner) { return inner }
                    if isLarger(clipped(node.bytes)) { return clipped(node.bytes) }
                    node = ts_node_parent(node)
                }
                return isLarger(0..<end) ? 0..<end : nil
            }
        }
        return found.map { text.point(at: $0.lowerBound)..<text.point(at: $0.upperBound) }
    }

    /// Between the brackets or quotes of a node, without the spaces next to them.
    private static func inside(_ node: TSNode, _ bytes: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        let count = ts_node_child_count(node)
        guard count >= 2 else { return nil }
        let first = ts_node_child(node, 0), last = ts_node_child(node, count - 1)
        guard !ts_node_is_named(first), !ts_node_is_named(last), first.bytes.count <= 2, let open = bytes[first.bytes].last, "{([`\"'".utf8.contains(open) else { return nil }
        var (start, end) = (first.bytes.upperBound, last.bytes.lowerBound)
        func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }
        while start < end, isSpace(bytes[start]) { start += 1 }
        while end > start, isSpace(bytes[end - 1]) { end -= 1 }
        return start < end ? start..<end : nil
    }
}
