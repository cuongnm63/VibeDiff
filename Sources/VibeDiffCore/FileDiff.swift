import Foundation

public struct Hunk: Equatable, Sendable {
    public let old: Range<Int>
    public let new: Range<Int>

    public init(old: Range<Int>, new: Range<Int>) {
        self.old = old
        self.new = new
    }
}

public enum DiffRow: Equatable, Sendable {
    case context(old: Int, new: Int), removed(old: Int), added(new: Int)
    case fold(id: Int, count: Int)   // id = first hidden new line
}

public struct FileDiff: Equatable, Sendable {
    public let old: TextLines
    public let new: TextLines
    public let hunks: [Hunk]

    static let contextLines = 3

    public init(old: TextLines, new: TextLines, hunks: [Hunk]) {
        self.old = old
        self.new = new
        self.hunks = hunks
    }

    public func unifiedRows(expanded: Set<Int>) -> [DiffRow] {
        var rows: [DiffRow] = []
        var oldPosition = 0
        var newPosition = 0
        func appendGap(upTo newEnd: Int, head: Int, tail: Int) {
            let length = max(0, newEnd - newPosition)
            func context(_ offsets: Range<Int>) {
                for offset in offsets { rows.append(.context(old: oldPosition + offset, new: newPosition + offset)) }
            }
            let hidden = length - head - tail
            if hidden <= 1 || expanded.contains(newPosition + head) {
                context(0..<length)
            } else {
                context(0..<head)
                rows.append(.fold(id: newPosition + head, count: hidden))
                context((length - tail)..<length)
            }
            oldPosition += length
            newPosition += length
        }
        for (index, hunk) in hunks.enumerated() {
            appendGap(upTo: hunk.new.lowerBound, head: index == 0 ? 0 : Self.contextLines, tail: Self.contextLines)
            rows += hunk.old.map { .removed(old: $0) }
            rows += hunk.new.map { .added(new: $0) }
            oldPosition = hunk.old.upperBound
            newPosition = hunk.new.upperBound
        }
        appendGap(upTo: new.count, head: hunks.isEmpty ? 0 : Self.contextLines, tail: 0)
        return rows
    }

    /// The first row of the next block of removed or added rows after `row`; nil when there is none.
    public static func nextChange(in rows: [DiffRow], after row: Int) -> Int? {
        guard row + 1 < rows.count else { return nil }
        return (max(0, row + 1)..<rows.count).first { isBlockStart(rows, $0) }
    }

    /// The first row of the last block that starts before `row`; nil when there is none.
    public static func previousChange(in rows: [DiffRow], before row: Int) -> Int? {
        guard row > 0, !rows.isEmpty else { return nil }
        return (0..<min(row, rows.count)).last { isBlockStart(rows, $0) }
    }

    static func isChange(_ row: DiffRow) -> Bool {
        switch row {
        case .removed, .added: true
        case .context, .fold: false
        }
    }

    public static func isBlockStart(_ rows: [DiffRow], _ index: Int) -> Bool {
        rows.indices.contains(index) && isChange(rows[index]) && (index == 0 || !isChange(rows[index - 1]))
    }

    /// Whether both sides agree with the hunks: every line outside them is equal and the line counts add up.
    var isConsistent: Bool {
        var oldPosition = 0
        var newPosition = 0
        func matches(length: Int) -> Bool {
            guard length >= 0, oldPosition + length <= old.count, newPosition + length <= new.count else { return false }
            return (0..<length).allSatisfy { old[oldPosition + $0] == new[newPosition + $0] }
        }
        for hunk in hunks {
            guard hunk.old.lowerBound - oldPosition == hunk.new.lowerBound - newPosition,
                  matches(length: hunk.new.lowerBound - newPosition),
                  hunk.old.upperBound <= old.count, hunk.new.upperBound <= new.count else { return false }
            oldPosition = hunk.old.upperBound
            newPosition = hunk.new.upperBound
        }
        return old.count - oldPosition == new.count - newPosition && matches(length: new.count - newPosition)
    }

    /// One hunk spanning everything between the common start and the common end of both sides.
    func commonEnvelope() -> [Hunk] {
        let shortest = min(old.count, new.count)
        var head = 0
        while head < shortest, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < shortest - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let hunk = Hunk(old: head..<(old.count - tail), new: head..<(new.count - tail))
        return hunk.old.isEmpty && hunk.new.isEmpty ? [] : [hunk]
    }

    /// Reads the `@@ -a,b +c,d @@` lines of a zero-context diff.
    static func parseHunks(_ output: Data) -> [Hunk] {
        output.split(separator: 0x0A).compactMap { line in
            guard line.starts(with: Array("@@ -".utf8)) else { return nil }
            let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
            guard fields.count >= 3, let old = range(fields[1].dropFirst()), let new = range(fields[2].dropFirst()) else { return nil }
            return Hunk(old: old, new: new)
        }
    }

    // With a length of 0 the start names the line before the position, so it is already the 0-based index.
    private static func range(_ field: Substring) -> Range<Int>? {
        let parts = field.split(separator: ",")
        guard let start = parts.first.flatMap({ Int($0) }) else { return nil }
        let length = parts.count > 1 ? Int(parts[1]) : 1
        guard let length else { return nil }
        let lower = length == 0 ? start : start - 1
        return lower..<(lower + length)
    }
}

public enum LoadedFile: Equatable, Sendable { case diff(FileDiff), message(String) }

extension GitClient {
    static let changingMessage = "This file keeps changing. Its diff could not be read."
    private static let attempts = 3

    public func load(_ file: ChangedFile, since base: String) async throws -> LoadedFile {
        try await load(file, since: base, readWorkingFile: FileContent.load)
    }

    func load(_ file: ChangedFile, since base: String,
              readWorkingFile: @Sendable (URL) throws -> FileContent) async throws -> LoadedFile {
        let old: TextLines
        if file.status == .added {
            old = TextLines("")
        } else {
            switch try await oldContent(of: file, since: base) {
            case .text(let lines): old = lines
            case let other: return .message(Self.message(for: other))
            }
        }

        var snapshot: FileDiff?
        for _ in 0..<Self.attempts {
            let new: TextLines
            do {
                switch try readWorkingFile(layout.root.appendingPathComponent(file.path)) {
                case .text(let lines): new = lines
                case let other: return .message(Self.message(for: other))
                }
            } catch let error as POSIXError where error.code == .ENOENT && file.status == .deleted {
                new = TextLines("")
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            }
            let (hunks, gitGaveUp) = try await hunks(for: file, since: base, old: old, new: new)
            let diff = FileDiff(old: old, new: new, hunks: hunks)
            if diff.isConsistent { return .diff(diff) }
            snapshot = diff
            if gitGaveUp { break }
        }
        guard let snapshot else { return .message(Self.changingMessage) }
        return .diff(FileDiff(old: snapshot.old, new: snapshot.new, hunks: snapshot.commonEnvelope()))
    }

    /// `gitGaveUp` is true when git itself says why it has no usable hunks, so asking again cannot help.
    private func hunks(for file: ChangedFile, since base: String, old: TextLines, new: TextLines) async throws
        -> (hunks: [Hunk], gitGaveUp: Bool) {
        if file.status == .added || (file.status == .deleted && new.count == 0) {
            return ([Hunk(old: 0..<old.count, new: 0..<new.count)].filter { !$0.old.isEmpty || !$0.new.isEmpty }, false)
        }
        let output = try await runOnIndexCopy([
            "--literal-pathspecs", "diff", "-U0", "--inter-hunk-context=0", "-M", "--no-relative",
            "--no-color", "--no-ext-diff", "--no-textconv", base, "--",
        ] + [file.oldPath, file.path].compactMap { $0 })
        let text = String(decoding: output, as: UTF8.self)
        let gaveUp = text.contains("\nBinary files ") || text.hasPrefix("Binary files ") || text.contains("\ndeleted file mode ")
        return (FileDiff.parseHunks(output), gaveUp)
    }

    private func oldContent(of file: ChangedFile, since base: String) async throws -> FileContent {
        let path = file.oldPath ?? file.path
        let entry = try await run(["--literal-pathspecs", "ls-tree", base, "--", path])
        // A symlink (120000) or submodule (160000) is not a blob of file content.
        if let mode = String(decoding: entry, as: UTF8.self).split(separator: " ").first,
           mode != "100644", mode != "100755" {
            return .notAFile
        }
        let object = "\(base):\(path)"
        let size = Int(String(decoding: try await run(["cat-file", "-s", object]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        if size > FileContent.sizeLimit { return .tooLarge(bytes: size) }
        return FileContent.decode(try await run(["cat-file", "blob", object]))
    }

    private static func message(for content: FileContent) -> String {
        switch content {
        case .binary: "Binary file"
        case .tooLarge(let bytes):
            "File is too large to show (\(String(format: "%.1f", (Double(bytes) / 1_048_576 * 10).rounded(.up) / 10)) MB)"
        case .notAFile: "Not a regular file"
        case .text: ""
        }
    }
}
