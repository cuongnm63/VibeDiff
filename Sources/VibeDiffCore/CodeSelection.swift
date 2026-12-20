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
    /// The code on a row in a column, see `DiffRow.line(in:)`; nil for a fold or filler.
    public func line(of row: DiffRow, in column: LineSide? = nil) -> Substring? {
        guard let (side, line) = row.line(in: column) else { return nil }
        let text = side == .old ? old : new
        return line < text.count ? text[line] : nil
    }

    /// The code between two positions, rows joined with `\n`. Fold and filler rows add nothing; the ends snap outward to whole characters.
    public func selectedText(_ rows: [DiffRow], in column: LineSide? = nil, from: TextPosition, to: TextPosition) -> String {
        let (start, end) = from <= to ? (from, to) : (to, from)
        guard start != end, start.row < rows.count, end.row >= 0 else { return "" }
        var parts: [String] = []
        for index in max(0, start.row)...min(end.row, rows.count - 1) {
            guard let line = line(of: rows[index], in: column) else { continue }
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
        case .context(_, let new), .added(let new), .changed(_, let new): return new
        case .fold(let id, _): return id
        case .removed(let old):
            return hunks.first { $0.old.contains(old) }?.new.lowerBound ?? 0
        }
    }
}

extension FileDiff {
    /// The index in `rows` (the rows of this diff) of the row that shows what `row` showed in `previous`.
    /// A removed or changed row is found by its old line; any other row by the line of the new version it shows.
    public func rowIndex(relocating row: DiffRow, from previous: FileDiff, in rows: [DiffRow]) -> Int {
        if let line = Self.changedOldLine(row), old.count > 0 {
            let moved = previous.old.relocate(line: line, in: old)
            if let index = rows.firstIndex(where: { Self.changedOldLine($0) == moved }) { return index }
            if let hunk = hunks.first(where: { $0.old.contains(moved) }),
               let index = rows.firstIndex(where: { Self.changedOldLine($0) == hunk.old.lowerBound }) { return index }
        }
        let target = previous.new.relocate(line: previous.newLine(near: row), in: new)
        return rows.firstIndex(coveringNewLine: target)
    }

    private static func changedOldLine(_ row: DiffRow) -> Int? { row.isChange ? row.oldLine : nil }

    /// The changed row at the start of a block; for one of the `deletions` of full mode, the first line it removed.
    public func changedRow(at start: Int, in rows: [DiffRow]) -> DiffRow? {
        if rows.indices.contains(start), rows[start].isChange { return rows[start] }
        let line = rows.indices.contains(start) ? rows[start].newLine : new.count
        return hunks.first { $0.new.isEmpty && $0.new.lowerBound == line }.map { .removed(old: $0.old.lowerBound) }
    }

    /// Where the block in `rows` starts, or the deletion, that holds the change `row` belonged to in `previous`.
    public func changeStart(relocating row: DiffRow, from previous: FileDiff, in rows: [DiffRow]) -> Int? {
        if let line = row.oldLine, old.count > 0 {
            let moved = previous.old.relocate(line: line, in: old)
            if let hunk = hunks.first(where: { $0.old.contains(moved) }) {
                let shown = rows.firstIndex { row in
                    row.isChange && (row.oldLine.map(hunk.old.contains) == true || row.newLine.map(hunk.new.contains) == true)
                }
                return shown ?? rows.boundary(aboveNewLine: hunk.new.lowerBound)
            }
        }
        return ChangeNavigation.blockStart(in: rows, containing: rowIndex(relocating: row, from: previous, in: rows))
    }
}

extension Array where Element == DiffRow {
    /// The place above the first row with that line of the new version or a later one.
    public func boundary(aboveNewLine line: Int) -> Int { firstIndex { $0.newLine.map { $0 >= line } ?? false } ?? count }

    /// The row that shows the line of `row`, a row of another mode of the same diff; nil when no row shows it.
    public func firstIndex(showing row: DiffRow) -> Int? {
        if let new = row.newLine { return firstIndex { $0.newLine == new } }
        if let old = row.oldLine { return firstIndex { $0.oldLine == old } }
        return nil
    }

    /// The first row that shows a line of the new version, or the fold that hides it; the nearest row when none does.
    public func firstIndex(coveringNewLine line: Int) -> Int {
        for (index, row) in enumerated() {
            switch row {
            case .context(_, let new), .added(let new), .changed(_, let new): if new >= line { return index }
            case .fold(let id, let count): if id + count > line { return index }
            case .removed: break
            }
        }
        return line > 0 ? Swift.max(0, count - 1) : 0
    }
}

extension TextLines {
    /// The line of `updated` with the same text. Of several, the one with the same place among them, or the nearest when some came or went.
    public func sameLine(as line: Int, in updated: TextLines) -> Int? {
        let text = self[line]
        let before = (0..<count).filter { self[$0] == text }, after = (0..<updated.count).filter { updated[$0] == text }
        if before.count == after.count { return after[before.firstIndex(of: line)!] }
        let guess = relocate(line: line, in: updated)
        return after.min { abs($0 - guess) < abs($1 - guess) }
    }

    /// Where a line of this version ends up in `updated`, from the lines both versions share at the start and the end.
    /// A line in the replaced section maps to the nearest line that is still there.
    public func relocate(line: Int, in updated: TextLines) -> Int {
        guard updated.count > 0, count > 0 else { return 0 }
        if self == updated { return Swift.max(0, Swift.min(line, count - 1)) }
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

    // MARK: Steps from a position, in UTF-16 units

    private static func index(_ offset: Int, in line: Substring) -> String.Index {
        line.utf16.index(line.startIndex, offsetBy: min(max(0, offset), line.utf16.count))
    }

    private static func offset(_ index: String.Index, in line: Substring) -> Int { line.utf16.distance(from: line.startIndex, to: index) }

    public static func nextCharacter(in line: Substring, after offset: Int) -> Int {
        let index = index(offset, in: line)
        return index == line.endIndex ? line.utf16.count : self.offset(line.index(after: index), in: line)
    }

    public static func previousCharacter(in line: Substring, before offset: Int) -> Int {
        let index = index(offset, in: line)
        return index == line.startIndex ? 0 : self.offset(line.index(before: index), in: line)
    }

    /// The end of the word or the symbols that follow, past spaces.
    public static func nextWord(in line: Substring, after offset: Int) -> Int {
        let rest = line[index(offset, in: line)...].drop(while: \.isWhitespace)
        guard let first = rest.first else { return line.utf16.count }
        return self.offset(rest.prefix { kind(of: $0) == kind(of: first) }.endIndex, in: line)
    }

    /// The start of the word or the symbols before, past spaces.
    public static func previousWord(in line: Substring, before offset: Int) -> Int {
        var rest = line[..<index(offset, in: line)]
        while rest.last?.isWhitespace == true { rest.removeLast() }
        guard let last = rest.last else { return 0 }
        while let character = rest.last, kind(of: character) == kind(of: last) { rest.removeLast() }
        return self.offset(rest.endIndex, in: line)
    }

    private static func kind(of character: Character) -> Int {
        if isWord(character) { return 0 }
        return character.isWhitespace ? 1 : 2
    }

    static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "$"
    }
}
