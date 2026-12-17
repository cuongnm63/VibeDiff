import Foundation

public struct TextPosition: Comparable, Sendable {
    public let row: Int
    public let utf16Offset: Int

    public init(row: Int, utf16Offset: Int) {
        self.row = row
        self.utf16Offset = utf16Offset
    }

    public static func < (a: TextPosition, b: TextPosition) -> Bool {
        (a.row, a.utf16Offset) < (b.row, b.utf16Offset)
    }
}

extension FileDiff {
    /// The code on a row; nil for a fold row.
    public func line(of row: DiffRow) -> Substring? {
        switch row {
        case .context(_, let new), .added(let new): new < self.new.count ? self.new[new] : nil
        case .removed(let old): old < self.old.count ? self.old[old] : nil
        case .fold: nil
        }
    }

    /// The code between two positions, rows joined with `\n`. Fold rows add nothing; the ends snap outward to whole characters.
    public func selectedText(_ rows: [DiffRow], from: TextPosition, to: TextPosition) -> String {
        let (start, end) = from <= to ? (from, to) : (to, from)
        guard start != end, start.row < rows.count, end.row >= 0 else { return "" }
        var parts: [String] = []
        for index in max(0, start.row)...min(end.row, rows.count - 1) {
            guard let line = line(of: rows[index]) else { continue }
            var lower = line.startIndex
            var upper = line.endIndex
            if index == start.row { lower = Self.boundary(line, start.utf16Offset, roundUp: false) }
            if index == end.row { upper = Self.boundary(line, end.utf16Offset, roundUp: true) }
            parts.append(lower < upper ? String(line[lower..<upper]) : "")
        }
        return parts.joined(separator: "\n")
    }

    private static func boundary(_ line: Substring, _ offset: Int, roundUp: Bool) -> String.Index {
        var position = 0
        var index = line.startIndex
        while index < line.endIndex {
            if offset <= position { return index }
            let next = line.index(after: index)
            let width = line.utf16.distance(from: index, to: next)
            if offset < position + width { return roundUp ? next : index }
            position += width
            index = next
        }
        return line.endIndex
    }

    /// The line of the new version nearest to a row; a removed row maps to where its hunk starts in the new version.
    public func newLine(near row: DiffRow) -> Int {
        switch row {
        case .context(_, let new), .added(let new): return new
        case .fold(let id, _): return id
        case .removed(let old):
            return hunks.first { $0.old.contains(old) }?.new.lowerBound ?? 0
        }
    }
}

extension FileDiff {
    /// The index in `rows` (the rows of this diff) of the row that shows what `row` showed in `previous`.
    /// A removed row is found by its own line; any other row by the line of the new version it shows.
    public func rowIndex(relocating row: DiffRow, from previous: FileDiff, in rows: [DiffRow]) -> Int {
        if case .removed(let line) = row, old.count > 0 {
            let moved = previous.old.relocate(line: line, in: old)
            if let index = rows.firstIndex(of: .removed(old: moved)) { return index }
            if let hunk = hunks.first(where: { $0.old.contains(moved) }),
               let index = rows.firstIndex(of: .removed(old: hunk.old.lowerBound)) { return index }
        }
        let target = previous.new.relocate(line: previous.newLine(near: row), in: new)
        return rows.firstIndex(coveringNewLine: target)
    }
}

extension Array where Element == DiffRow {
    /// The first row that shows a line of the new version, or the fold that hides it; the nearest row when none does.
    public func firstIndex(coveringNewLine line: Int) -> Int {
        for (index, row) in enumerated() {
            switch row {
            case .context(_, let new), .added(let new): if new >= line { return index }
            case .fold(let id, let count): if id + count > line { return index }
            case .removed: break
            }
        }
        return line > 0 ? Swift.max(0, count - 1) : 0
    }
}

extension TextLines {
    /// Where a line of this version ends up in `updated`, from the lines both versions share at the start and the end.
    /// A line in the replaced section maps to the nearest line that is still there.
    public func relocate(line: Int, in updated: TextLines) -> Int {
        guard updated.count > 0, count > 0 else { return 0 }
        let shortest = Swift.min(count, updated.count)
        var head = 0
        while head < shortest, sameLine(head, updated, head) { head += 1 }
        var tail = 0
        while tail < shortest - head, sameLine(count - 1 - tail, updated, updated.count - 1 - tail) { tail += 1 }
        let result: Int
        if line < head {
            result = line
        } else if line >= count - tail {
            result = line + updated.count - count
        } else {
            let replaced = updated.count - tail - head
            result = replaced > 0 ? head + Swift.min(line - head, replaced - 1) : head
        }
        return Swift.max(0, Swift.min(result, updated.count - 1))
    }

    private func sameLine(_ line: Int, _ other: TextLines, _ otherLine: Int) -> Bool {
        self[line].utf8.elementsEqual(other[otherLine].utf8)
    }

    /// A cheap guess of the width of a line in monospaced columns: tabs advance to the next stop, wide characters count 2,
    /// combining marks 0. Never decodes the line.
    public func estimatedColumns(ofLine line: Int, tabWidth: Int) -> Int {
        let range = byteRange(ofLine: line)
        return text.utf8.withContiguousStorageIfAvailable { bytes in
            var column = 0
            var index = range.lowerBound
            while index < range.upperBound {
                let byte = bytes[index]
                switch byte {
                case 0x09: column += tabWidth - column % tabWidth
                case ..<0x80: column += 1
                case 0x80..<0xC0: break
                case 0xCC: if index + 1 < range.upperBound, bytes[index + 1] < 0xC0 { index += 1 }
                case 0xCD: column += index + 1 < range.upperBound && bytes[index + 1] < 0xB0 ? 0 : 1
                case 0xC2...0xDF: column += 1
                case 0xE3...0xED: column += 2
                case 0xE0...0xEF: column += 1
                default: column += 2
                }
                index += 1
            }
            return column
        } ?? 0
    }
}

public enum TextWords {
    /// The run around a position in UTF-16 units: a word (letters, digits, `_`, `$`), spaces or other symbols.
    public static func range(in line: Substring, containing offset: Int) -> Range<Int> {
        var characters: [(kind: Int, start: Int, end: Int)] = []
        var position = 0
        for character in line {
            let width = character.utf16.count
            characters.append((kind(of: character), position, position + width))
            position += width
        }
        guard !characters.isEmpty else { return 0..<0 }
        var at = characters.firstIndex { offset < $0.end } ?? characters.count - 1
        at = Swift.max(0, at)
        var first = at
        var last = at
        while first > 0, characters[first - 1].kind == characters[at].kind { first -= 1 }
        while last + 1 < characters.count, characters[last + 1].kind == characters[at].kind { last += 1 }
        return characters[first].start..<characters[last].end
    }

    private static func kind(of character: Character) -> Int {
        if character.isLetter || character.isNumber || character == "_" || character == "$" { return 0 }
        return character.isWhitespace ? 1 : 2
    }
}
