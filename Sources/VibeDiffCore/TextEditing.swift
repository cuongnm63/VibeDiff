import Foundation

/// A change of a text: UTF-8 offsets in it, and what comes there instead.
public struct TextEdit: Equatable, Sendable {
    public var range: Range<Int>
    public var text: String

    public init(range: Range<Int>, text: String) {
        self.range = range
        self.text = text
    }
}

extension TextLines {
    public var newline: String { count > 0 && byteRange(ofLine: 0).upperBound + 1 < (count > 1 ? byteOffset(ofLine: 1) : text.utf8.count) ? "\r\n" : "\n" }

    /// An empty file has no line to stand in, so one is shown.
    public var orEmptyLine: TextLines { count == 0 ? TextLines("\n") : self }

    public func utf8Offset(line: Int, utf16Offset: Int) -> Int {
        guard line >= 0, line < count else { return line < 0 ? 0 : text.utf8.count }
        let content = self[line], index = content.utf16.index(content.startIndex, offsetBy: max(0, utf16Offset), limitedBy: content.endIndex) ?? content.endIndex
        return byteOffset(ofLine: line) + content.utf8.distance(from: content.startIndex, to: index)
    }

    /// The line that holds a byte, its line break included.
    func line(ofUTF8 offset: Int) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if byteOffset(ofLine: middle) <= offset { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    public func place(ofUTF8 offset: Int) -> (line: Int, utf16Offset: Int) {
        guard count > 0 else { return (0, 0) }
        let line = line(ofUTF8: offset), content = self[line], length = min(max(0, offset - byteOffset(ofLine: line)), content.utf8.count)
        return (line, content.utf16.distance(from: content.startIndex, to: content.utf8.index(content.startIndex, offsetBy: length)))
    }

    // What input methods count in.
    public func utf16Offset(ofUTF8 offset: Int) -> Int {
        text.utf16.distance(from: text.startIndex, to: text.utf8.index(text.startIndex, offsetBy: min(max(0, offset), text.utf8.count)))
    }

    public func utf8Offset(ofUTF16 offset: Int) -> Int {
        text.utf8.distance(from: text.startIndex, to: text.utf16.index(text.startIndex, offsetBy: max(0, offset), limitedBy: text.endIndex) ?? text.endIndex)
    }

    public func string(inUTF8 range: Range<Int>) -> String {
        let utf8 = text.utf8, start = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
        return String(text[start..<utf8.index(start, offsetBy: range.count)])
    }

    public func applying(_ edit: TextEdit) -> TextLines {
        var text = text
        let start = text.utf8.index(text.startIndex, offsetBy: edit.range.lowerBound)
        text.replaceSubrange(start..<text.utf8.index(start, offsetBy: edit.range.count), with: edit.text)
        return TextLines(text)
    }

    /// What one step of indentation is in this file.
    public var indentation: String {
        var found: Int?
        for line in 0..<Swift.min(count, 400) {
            let content = self[line]
            if content.first == "\t" { return "\t" }
            let spaces = content.prefix { $0 == " " }.count
            // " * " of a comment is none.
            if spaces > 1, spaces < content.count { found = Swift.min(found ?? spaces, spaces) }
        }
        return String(repeating: " ", count: found.map { Swift.min($0, 8) } ?? 2)
    }
}

extension FileDiff {
    /// The same comparison after a change of the new version. Close to what git says, which comes when the file is saved.
    public func applying(_ edit: TextEdit) -> FileDiff {
        let text = new.applying(edit)
        guard new.count > 0, text.count > 0 else { return FileDiff(old: old, new: text, hunks: FileDiff(old: old, new: text, hunks: []).commonEnvelope()) }
        let growth = text.count - new.count
        var lower = new.line(ofUTF8: edit.range.lowerBound), upper = Swift.min(new.line(ofUTF8: edit.range.upperBound) + 1, new.count)
        // At the very end of a text it stands behind the last line.
        upper = Swift.max(upper, lower)
        var first = hunks.startIndex
        while first < hunks.endIndex, hunks[first].new.upperBound < lower { first += 1 }
        var last = first
        while last < hunks.endIndex, hunks[last].new.lowerBound <= upper {
            lower = Swift.min(lower, hunks[last].new.lowerBound)
            upper = Swift.max(upper, hunks[last].new.upperBound)
            last += 1
        }
        func shift(before index: Int) -> Int { index > 0 ? hunks[index - 1].old.upperBound - hunks[index - 1].new.upperBound : 0 }
        var was = (lower + shift(before: first))..<(upper + shift(before: last)), now = lower..<(upper + growth)
        while !was.isEmpty, !now.isEmpty, old[was.lowerBound] == text[now.lowerBound] { (was, now) = (was.dropFirst(), now.dropFirst()) }
        while !was.isEmpty, !now.isEmpty, old[was.upperBound - 1] == text[now.upperBound - 1] { (was, now) = (was.dropLast(), now.dropLast()) }
        return FileDiff(old: old, new: text, hunks: hunks[..<first] + (was.isEmpty && now.isEmpty ? [] : [Hunk(old: was, new: now)]) + hunks[last...].map {
            Hunk(old: $0.old, new: ($0.new.lowerBound + growth)..<($0.new.upperBound + growth))
        })
    }

    /// With a line to type in when the new version has none.
    public var orEmptyLine: FileDiff {
        guard new.count == 0 else { return self }
        let line = new.orEmptyLine
        return old.count == 0 ? FileDiff(old: line, new: line, hunks: []) : FileDiff(old: old, new: line, hunks: [Hunk(old: 0..<old.count, new: 0..<1)])
    }
}

/// What was typed into one file, for taking it back in steps that a person would call one.
public struct EditHistory: Sendable {
    public struct Step: Equatable, Sendable {
        public var start: Int
        public var removed: String
        public var inserted: String
        /// Where the selection was, for showing it again.
        public var before: Range<Int>
        public var undoing: TextEdit { TextEdit(range: start..<(start + inserted.utf8.count), text: removed) }
        public var redoing: TextEdit { TextEdit(range: start..<(start + removed.utf8.count), text: inserted) }
    }

    static let limit = 1000
    static let pause: Duration = .seconds(1)
    private var done: [Step] = [], undone: [Step] = []
    private var last: ContinuousClock.Instant?
    /// The version that the steps belong to; after a change by someone else they fit nowhere.
    private var text: TextLines?

    public init() {}

    public func canUndo(_ text: TextLines) -> Bool { !done.isEmpty && self.text == text }
    public func canRedo(_ text: TextLines) -> Bool { !undone.isEmpty && self.text == text }

    /// The next letter begins a new step.
    public mutating func pauseHere() { last = nil }

    public mutating func note(_ edit: TextEdit, in text: TextLines, giving result: TextLines, selection: Range<Int>, at now: ContinuousClock.Instant = .now) {
        if self.text != text { (done, undone, last) = ([], [], nil) }
        let removed = text.string(inUTF8: edit.range)
        self.text = result
        undone = []
        if let last, now - last < Self.pause, !edit.text.contains(where: \.isNewline), let joined = done.last.flatMap({ Self.join($0, edit, removed) }) {
            done[done.count - 1] = joined
        } else {
            done.append(Step(start: edit.range.lowerBound, removed: removed, inserted: edit.text, before: selection))
            if done.count > Self.limit { done.removeFirst() }
        }
        last = edit.text.contains(where: \.isNewline) ? nil : now
    }

    /// Typing goes on at its end, takes back some of it, as input methods do to add an accent, or deletes on to the left.
    private static func join(_ step: Step, _ edit: TextEdit, _ removed: String) -> Step? {
        var step = step
        let end = step.start + step.inserted.utf8.count
        if edit.range.upperBound == end, edit.range.lowerBound >= step.start {
            step.inserted = String(decoding: step.inserted.utf8.prefix(edit.range.lowerBound - step.start), as: UTF8.self) + edit.text
            return step
        }
        if step.inserted.isEmpty, edit.text.isEmpty, edit.range.upperBound == step.start {
            step.start = edit.range.lowerBound
            step.removed = removed + step.removed
            return step
        }
        return nil
    }

    public mutating func undo(_ text: TextLines) -> Step? {
        guard canUndo(text), let step = done.popLast() else { return nil }
        undone.append(step)
        (self.text, last) = (text.applying(step.undoing), nil)
        return step
    }

    public mutating func redo(_ text: TextLines) -> Step? {
        guard canRedo(text), let step = undone.popLast() else { return nil }
        done.append(step)
        (self.text, last) = (text.applying(step.redoing), nil)
        return step
    }
}

/// The text of the file on screen while it is typed in.
struct Draft {
    let path: String
    let url: URL
    /// What the file held when it was read or written last.
    var disk: Data
    let hasMark: Bool
    var text: TextLines
    var isSaved = true

    private static let mark = Data([0xEF, 0xBB, 0xBF])

    /// nil when the file holds something else than `text` by now. Only UTF-8: others could not hold every letter.
    init?(path: String, url: URL, text: TextLines) throws {
        // Follows no link, as `FileContent.load`.
        guard case .text(let now) = try FileContent.load(url), now == text else { return nil }
        disk = try Data(contentsOf: url)
        hasMark = disk.starts(with: Self.mark)
        guard (hasMark ? disk.dropFirst(3) : disk[...]).elementsEqual(text.text.utf8) else {
            throw GitError(message: "Only files in UTF-8 can be changed here.")
        }
        (self.path, self.url, self.text) = (path, url, text)
    }

    var data: Data { (hasMark ? Self.mark : Data()) + Data(text.text.utf8) }
}

/// Typed text that could not go into its file.
public struct UnsavedText: Sendable {
    public let path: String
    public let problem: String
    let url: URL
    let data: Data
    public var text: String { String(decoding: data, as: UTF8.self) }

    public func write() throws { try Self.write(data, to: url) }

    /// In one step, and the file keeps its permissions.
    static func write(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: url.path) else { return try data.write(to: url) }
        guard files.isWritableFile(atPath: url.path) else { throw GitError(message: "It is not writable.") }
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: folder) }
        let new = folder.appendingPathComponent(url.lastPathComponent)
        try data.write(to: new)
        _ = try files.replaceItemAt(url, withItemAt: new)
    }
}
