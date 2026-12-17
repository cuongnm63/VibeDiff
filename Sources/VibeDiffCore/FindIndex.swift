import Foundation

/// A place where the searched text is on screen, or would be if its fold were open.
public struct FindMatch: Hashable, Sendable {
    /// Where its row is among the rows of the mode with every fold open.
    public let row: Int
    /// The version and line the text comes from, see `DiffRow.line(in:)`.
    public let side: LineSide
    public let line: Int
    /// In UTF-16 units of the line.
    public let range: Range<Int>
    /// The half of split mode it is shown in; nil in the other modes.
    public let column: LineSide?

    public init(row: Int, side: LineSide, line: Int, range: Range<Int>, column: LineSide?) {
        self.row = row
        self.side = side
        self.line = line
        self.range = range
        self.column = column
    }

    /// Whether both stand for the same characters of the same version, in whatever mode.
    public func isSameText(as other: FindMatch) -> Bool {
        side == other.side && line == other.line && range == other.range
    }
}

/// What a search found: the matches in the order of the rows, and the same ranges by line for drawing.
public struct FindResult: Sendable {
    public private(set) var matches: [FindMatch] = []
    fileprivate var old = LineRanges()
    fileprivate var new = LineRanges()

    public init() {}

    /// The matches of one line of a version, in UTF-16 units.
    public func ranges(_ side: LineSide, _ line: Int) -> ArraySlice<Range<Int>> { side == .old ? old[line] : new[line] }

    fileprivate init(old: LineRanges, new: LineRanges, rows: [DiffRow], columns: [LineSide?]) {
        self.old = old
        self.new = new
        for (index, row) in rows.enumerated() {
            for column in columns {
                guard let (side, line) = row.line(in: column) else { continue }
                for range in ranges(side, line) { matches.append(FindMatch(row: index, side: side, line: line, range: range, column: column)) }
            }
        }
    }
}

/// The ranges found in every line, in one array: a short text has far more matches than a file has lines.
private struct LineRanges: Sendable {
    private var ranges: [Range<Int>] = []
    /// Where the ranges of each line begin; lines after the last match are missing.
    private var starts: [Int] = []

    var isEmpty: Bool { ranges.isEmpty }

    subscript(line: Int) -> ArraySlice<Range<Int>> {
        guard line < starts.count else { return [] }
        return ranges[starts[line]..<(line + 1 < starts.count ? starts[line + 1] : ranges.count)]
    }

    /// Lines are added from top to bottom.
    mutating func append(_ range: Range<Int>, line: Int) {
        while starts.count <= line { starts.append(ranges.count) }
        ranges.append(range)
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
    public func search(_ typed: String, in mode: DiffMode) -> FindResult {
        let wanted = typed.prefix { !$0.isNewline }.flatMap { FoldedText.fold($0).utf8 }
        guard !wanted.isEmpty else { return FindResult() }
        let (old, new) = (old.ranges(of: wanted), new.ranges(of: wanted))
        guard !old.isEmpty || !new.isEmpty else { return FindResult() }
        return FindResult(old: old, new: new, rows: diff.rows(in: mode, expanded: nil), columns: mode == .split ? [.old, .new] : [nil])
    }
}

/// The lines of one version in lower case and composed form, as UTF-8.
private struct FoldedText: Sendable {
    private static let insideCharacter = UInt32.max
    /// The lower case of Latin letters that are one composed character, Vietnamese ones included; 0 for anything else.
    private static let simpleLowercase: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 0x1F00)
        for value in [0x20..<UInt32(0x300), 0x1E00..<0x1F00].joined() {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let lower = scalar.properties.lowercaseMapping.unicodeScalars
            if lower.count == 1, let only = lower.first { table[Int(value)] = only.value }
        }
        table[0x09] = 0x09
        return table
    }()

    private var bytes: [UInt8] = []
    private var starts: [Int] = []
    /// For lines with letters beyond ASCII: where each folded byte, and the end, is in the real line in UTF-16 units.
    private var offsets: [UInt32] = []
    /// Where a line begins in `offsets`; nil for an ASCII line, where both are the same.
    private var offsetStarts: [Int?] = []

    init(_ lines: TextLines) {
        bytes.reserveCapacity(lines.text.utf8.count + 1)
        starts.reserveCapacity(lines.count)
        offsetStarts.reserveCapacity(lines.count)
        lines.text.utf8.withContiguousStorageIfAvailable { text in
            for line in 0..<lines.count {
                starts.append(bytes.count)
                let part = UnsafeBufferPointer(rebasing: text[lines.byteRange(ofLine: line)])
                if part.allSatisfy({ $0 < 0x80 }) {
                    offsetStarts.append(nil)
                    for byte in part { bytes.append(byte &- 0x41 < 26 ? byte | 0x20 : byte) }
                } else {
                    offsetStarts.append(offsets.count)
                    if !appendLatin(part) { appendAny(lines[line]) }
                }
                bytes.append(0x0A)
            }
        }
    }

    /// The fast way, for lines of plain composed letters; false, with nothing added, when the line has anything else.
    private mutating func appendLatin(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        let (byteCount, offsetCount) = (bytes.count, offsets.count)
        var real: UInt32 = 0
        var index = 0
        while index < line.count {
            let first = UInt32(line[index])
            let value: UInt32
            // The text is valid UTF-8, so the first byte tells how many follow.
            switch first {
            case ..<0x80: (value, index) = (first, index + 1)
            case ..<0xE0: (value, index) = ((first & 0x1F) << 6 | UInt32(line[index + 1]) & 0x3F, index + 2)
            case ..<0xF0: (value, index) = ((first & 0x0F) << 12 | (UInt32(line[index + 1]) & 0x3F) << 6 | UInt32(line[index + 2]) & 0x3F, index + 3)
            default: value = .max
            }
            let lower = value < Self.simpleLowercase.count ? Self.simpleLowercase[Int(value)] : 0
            guard lower != 0 else {
                bytes.removeLast(bytes.count - byteCount)
                offsets.removeLast(offsets.count - offsetCount)
                return false
            }
            offsets.append(real)
            if lower < 0x80 {
                bytes.append(UInt8(lower))
            } else if lower < 0x800 {
                bytes.append(UInt8(0xC0 | lower >> 6))
                bytes.append(UInt8(0x80 | lower & 0x3F))
                offsets.append(Self.insideCharacter)
            } else {
                bytes.append(UInt8(0xE0 | lower >> 12))
                bytes.append(UInt8(0x80 | lower >> 6 & 0x3F))
                bytes.append(UInt8(0x80 | lower & 0x3F))
                offsets.append(Self.insideCharacter)
                offsets.append(Self.insideCharacter)
            }
            real += 1
        }
        offsets.append(real)
        return true
    }

    private mutating func appendAny(_ line: Substring) {
        var real: UInt32 = 0
        // One character at a time: a lower-case emoji sequence can fall apart into several characters.
        for character in line {
            for (index, byte) in Self.fold(character).utf8.enumerated() {
                bytes.append(byte)
                offsets.append(index == 0 ? real : Self.insideCharacter)
            }
            real += UInt32(character.utf16.count)
        }
        offsets.append(real)
    }

    static func fold(_ character: Character) -> String {
        let scalars = character.unicodeScalars
        if scalars.count == 1, let only = scalars.first, only.value < simpleLowercase.count,
           let lower = Unicode.Scalar(simpleLowercase[Int(only.value)]), lower.value != 0 {
            return String(lower)
        }
        return String(character).lowercased().precomposedStringWithCanonicalMapping
    }

    func ranges(of wanted: [UInt8]) -> LineRanges {
        var found = LineRanges()
        bytes.withUnsafeBytes { text in
            guard let base = text.baseAddress else { return }
            var position = 0
            var line = 0
            while let hit = memmem(base + position, text.count - position, wanted, wanted.count) {
                let start = UnsafeRawPointer(hit) - base
                while line + 1 < starts.count, starts[line + 1] <= start { line += 1 }
                if let range = realRange(start - starts[line], wanted.count, line) {
                    found.append(range, line: line)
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
        guard let first = offsetStarts[line] else { return start..<(start + count) }
        let (lower, upper) = (offsets[first + start], offsets[first + start + count])
        return lower == Self.insideCharacter || upper == Self.insideCharacter ? nil : Int(lower)..<Int(upper)
    }
}
