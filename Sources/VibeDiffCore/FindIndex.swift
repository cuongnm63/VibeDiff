import Foundation

/// A place where the searched text is on screen, or would be if its fold were open.
public struct FindMatch: Hashable, Sendable {
    /// The version and line the text comes from, see `DiffRow.line(in:)`.
    public let side: LineSide
    public let line: Int
    /// In UTF-16 units of the line.
    public let range: Range<Int>
    /// The half of split mode it is shown in; nil in the other modes.
    public let column: LineSide?

    public init(side: LineSide, line: Int, range: Range<Int>, column: LineSide?) {
        self.side = side
        self.line = line
        self.range = range
        self.column = column
    }
}

/// Finds text in a diff without regard to case and to how accented letters are composed. Making one reads both
/// versions once; a search is then fast enough for every keystroke.
public struct FindIndex: Sendable {
    public let diff: FileDiff
    private let old: FoldedText
    private let new: FoldedText

    public init(_ diff: FileDiff) {
        self.diff = diff
        new = FoldedText(diff.new)
        // An unchanged file has the same text twice.
        old = diff.hunks.isEmpty && diff.old == diff.new ? new : FoldedText(diff.old)
    }

    /// The matches in the rows of a mode from top to bottom, with the text of every fold; in split mode left before right.
    /// Only the first line of `typed` is searched for, and matches never overlap.
    public func matches(of typed: String, in mode: DiffMode) -> [FindMatch] {
        let wanted = FoldedText.fold(typed.prefix { !$0.isNewline })
        guard !wanted.isEmpty else { return [] }
        let found = (old: old.ranges(of: wanted), new: new.ranges(of: wanted))
        guard !found.old.isEmpty || !found.new.isEmpty else { return [] }
        var matches: [FindMatch] = []
        let columns: [LineSide?] = mode == .split ? [.old, .new] : [nil]
        for row in diff.rows(in: mode, expanded: nil) {
            for column in columns {
                guard let (side, line) = row.line(in: column), let ranges = side == .old ? found.old[line] : found.new[line] else { continue }
                for range in ranges { matches.append(FindMatch(side: side, line: line, range: range, column: column)) }
            }
        }
        return matches
    }
}

/// The lines of one version in lower case and composed form, as UTF-8.
private struct FoldedText: Sendable {
    /// Where the characters of a line with letters beyond ASCII begin, in the folded and in the real line; the last entry is the end.
    private struct Characters {
        var folded: [Int] = [0]
        var real: [Int] = [0]
    }

    private var bytes: [UInt8] = []
    private var starts: [Int] = []
    private var characters: [Int: Characters] = [:]

    static func fold(_ text: Substring) -> [UInt8] { Array(text.lowercased().precomposedStringWithCanonicalMapping.utf8) }

    init(_ lines: TextLines) {
        bytes.reserveCapacity(lines.text.utf8.count + 1)
        starts.reserveCapacity(lines.count)
        for line in 0..<lines.count {
            starts.append(bytes.count)
            let isASCII = lines.text.utf8.withContiguousStorageIfAvailable { text in
                let part = text[lines.byteRange(ofLine: line)]
                guard part.allSatisfy({ $0 < 0x80 }) else { return false }
                bytes.append(contentsOf: part.lazy.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 })
                return true
            } ?? false
            if !isASCII { appendAccented(lines[line], line) }
            bytes.append(0x0A)
        }
    }

    private mutating func appendAccented(_ text: Substring, _ line: Int) {
        let folded = text.lowercased().precomposedStringWithCanonicalMapping
        var map = Characters()
        // Folding changes the letters but not how many characters there are.
        for (real, changed) in zip(text, folded) {
            map.real.append(map.real[map.real.count - 1] + real.utf16.count)
            map.folded.append(map.folded[map.folded.count - 1] + changed.utf8.count)
        }
        characters[line] = map
        bytes.append(contentsOf: folded.utf8)
    }

    func ranges(of wanted: [UInt8]) -> [Int: [Range<Int>]] {
        var found: [Int: [Range<Int>]] = [:]
        bytes.withUnsafeBytes { text in
            guard let base = text.baseAddress else { return }
            var position = 0
            var line = 0
            while let hit = memmem(base + position, text.count - position, wanted, wanted.count) {
                let start = UnsafeRawPointer(hit) - base
                while line + 1 < starts.count, starts[line + 1] <= start { line += 1 }
                if let range = realRange(start - starts[line], wanted.count, line) {
                    found[line, default: []].append(range)
                    position = start + wanted.count
                } else {
                    position = start + 1
                }
            }
        }
        return found
    }

    /// nil when the match begins or ends inside a character.
    private func realRange(_ start: Int, _ count: Int, _ line: Int) -> Range<Int>? {
        guard let map = characters[line] else { return start..<(start + count) }
        guard let lower = Self.index(of: start, in: map.folded), let upper = Self.index(of: start + count, in: map.folded) else { return nil }
        return map.real[lower]..<map.real[upper]
    }

    private static func index(of offset: Int, in sorted: [Int]) -> Int? {
        var low = 0
        var high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < offset { low = middle + 1 } else { high = middle }
        }
        return low < sorted.count && sorted[low] == offset ? low : nil
    }
}
