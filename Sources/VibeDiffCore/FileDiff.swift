import Foundation

public struct Hunk: Equatable, Sendable {
    public let old: Range<Int>
    public let new: Range<Int>

    public init(old: Range<Int>, new: Range<Int>) {
        self.old = old
        self.new = new
    }
}

public enum LineSide: Sendable { case old, new }

public enum DiffMode: String, CaseIterable, Sendable { case unified, split, full }

/// A row of the code pane in any mode.
public enum DiffRow: Equatable, Sendable {
    case context(old: Int, new: Int), removed(old: Int), added(new: Int)
    case changed(old: Int, new: Int)   // a removed and an added line side by side, in split mode only
    case fold(id: Int, count: Int)   // id = first hidden new line

    public var isChange: Bool {
        switch self {
        case .removed, .added, .changed: true
        case .context, .fold: false
        }
    }

    public var oldLine: Int? {
        switch self {
        case .context(let old, _), .removed(let old), .changed(let old, _): old
        case .added, .fold: nil
        }
    }

    public var newLine: Int? {
        switch self {
        case .context(_, let new), .added(let new), .changed(_, let new): new
        case .removed, .fold: nil
        }
    }

    /// The line that a column of split mode shows, or the only column when `column` is nil; nil for a fold or filler.
    /// A context line always comes from the new version: both are equal, and only the new one always has syntax colors.
    public func line(in column: LineSide?) -> (side: LineSide, line: Int)? {
        switch self {
        case .context(_, let new): (.new, new)
        case .removed(let old): column == .new ? nil : (.old, old)
        case .added(let new): column == .old ? nil : (.new, new)
        case .changed(let old, let new): column == .old ? (.old, old) : (.new, new)
        case .fold: nil
        }
    }
}

public struct SplitRow: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case context, changed, fold(id: Int, count: Int) }
    public let left, right: Int?
    public let kind: Kind

    var row: DiffRow {
        if case .fold(let id, let count) = kind { return .fold(id: id, count: count) }
        switch (left, right) {
        case (let old?, let new?): return kind == .context ? .context(old: old, new: new) : .changed(old: old, new: new)
        case (let old?, nil): return .removed(old: old)
        case (nil, let new?): return .added(new: new)
        case (nil, nil): preconditionFailure("A split row needs a line on at least one side")
        }
    }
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

    /// `expanded` nil opens every fold.
    public func rows(in mode: DiffMode, expanded: Set<Int>?) -> [DiffRow] {
        switch mode {
        case .unified: unifiedRows(expanded: expanded)
        case .split: splitRows(expanded: expanded).map(\.row)
        case .full: fullRows()
        }
    }

    public func unifiedRows(expanded: Set<Int>?) -> [DiffRow] {
        layout(expanded: expanded, context: { .context(old: $0, new: $1) }, fold: { .fold(id: $0, count: $1) }) { hunk in
            hunk.old.map { .removed(old: $0) } + hunk.new.map { .added(new: $0) }
        }
    }

    /// Old lines left, new lines right; removed line i of a block stands next to its added line i.
    public func splitRows(expanded: Set<Int>?) -> [SplitRow] {
        layout(expanded: expanded, context: { SplitRow(left: $0, right: $1, kind: .context) },
               fold: { SplitRow(left: nil, right: nil, kind: .fold(id: $0, count: $1)) }) { hunk in
            (0..<max(hunk.old.count, hunk.new.count)).map { offset in
                SplitRow(left: offset < hunk.old.count ? hunk.old.lowerBound + offset : nil,
                         right: offset < hunk.new.count ? hunk.new.lowerBound + offset : nil, kind: .changed)
            }
        }
    }

    /// Every line of the new version, so row and line numbers agree; the old version when the new one has no lines.
    public func fullRows() -> [DiffRow] {
        if new.count == 0 { return (0..<old.count).map { .removed(old: $0) } }
        return layout(expanded: nil, context: { .context(old: $0, new: $1) }, fold: { .fold(id: $0, count: $1) }) { hunk in
            hunk.new.map { .added(new: $0) }
        }
    }

    /// Where `fullRows` hides a block that only removed lines: n is the boundary above new line n, or below the last line.
    public var deletions: [Int] {
        new.count == 0 ? [] : hunks.filter { $0.new.isEmpty && !$0.old.isEmpty }.map(\.new.lowerBound)
    }

    /// The line on the other side that a changed line is compared with; nil when it has none.
    public func pair(of line: Int, on side: LineSide) -> Int? {
        let own = side == .old ? \Hunk.old : \Hunk.new
        let other = side == .old ? \Hunk.new : \Hunk.old
        var low = 0
        var high = hunks.count
        while low < high {
            let middle = (low + high) / 2
            if hunks[middle][keyPath: own].upperBound <= line { low = middle + 1 } else { high = middle }
        }
        guard low < hunks.count, hunks[low][keyPath: own].contains(line) else { return nil }
        let offset = line - hunks[low][keyPath: own].lowerBound
        let range = hunks[low][keyPath: other]
        return offset < range.count ? range.lowerBound + offset : nil
    }

    /// The rows between and inside the hunks; `expanded` nil means no folds at all.
    private func layout<Row>(expanded: Set<Int>?, context: (_ old: Int, _ new: Int) -> Row, fold: (_ id: Int, _ count: Int) -> Row,
                             changes: (Hunk) -> [Row]) -> [Row] {
        var rows: [Row] = []
        var oldPosition = 0
        var newPosition = 0
        func appendGap(upTo newEnd: Int, head: Int, tail: Int) {
            let length = max(0, newEnd - newPosition)
            func show(_ offsets: Range<Int>) {
                for offset in offsets { rows.append(context(oldPosition + offset, newPosition + offset)) }
            }
            let hidden = length - head - tail
            if hidden <= 1 || expanded?.contains(newPosition + head) != false {
                show(0..<length)
            } else {
                show(0..<head)
                rows.append(fold(newPosition + head, hidden))
                show((length - tail)..<length)
            }
            oldPosition += length
            newPosition += length
        }
        for (index, hunk) in hunks.enumerated() {
            appendGap(upTo: hunk.new.lowerBound, head: index == 0 ? 0 : Self.contextLines, tail: Self.contextLines)
            rows += changes(hunk)
            oldPosition = hunk.old.upperBound
            newPosition = hunk.new.upperBound
        }
        appendGap(upTo: new.count, head: hunks.isEmpty ? 0 : Self.contextLines, tail: 0)
        return rows
    }

    /// The first row of the next block of changed rows after `row`, or the next of the `deletions`; nil when there is none.
    public static func nextChange(in rows: [DiffRow], after row: Int, deletions: [Int] = []) -> Int? {
        let first = max(0, row + 1)
        let block = first < rows.count ? (first..<rows.count).first { isBlockStart(rows, $0) } : nil
        return [block, deletions.first { $0 >= first }].compactMap(\.self).min()
    }

    /// The first row of the last block that starts before `row`, or the last of the `deletions` before it; nil when there is none.
    public static func previousChange(in rows: [DiffRow], before row: Int, deletions: [Int] = []) -> Int? {
        let block = (0..<max(0, min(row, rows.count))).last { isBlockStart(rows, $0) }
        return [block, deletions.last { $0 < row }].compactMap(\.self).max()
    }

    public static func isBlockStart(_ rows: [DiffRow], _ index: Int) -> Bool {
        rows.indices.contains(index) && rows[index].isChange && (index == 0 || !rows[index - 1].isChange)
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
    static let missingMessage = "This file no longer exists."
    private static let attempts = 3

    public func load(_ file: ChangedFile, since base: String) async throws -> LoadedFile {
        try await load(file, since: base, readWorkingFile: FileContent.load)
    }

    func load(_ file: ChangedFile, since base: String,
              readWorkingFile: @Sendable (URL) throws -> FileContent) async throws -> LoadedFile {
        if let revision = file.revision { return try await load(file, at: revision) }
        if file.status == .unchanged { return try loadUnchanged(file, readWorkingFile) }
        let old: TextLines
        if file.status == .added {
            old = TextLines("")
        } else {
            switch try await oldContent(of: file, since: base) {
            case .text(let lines): old = lines
            case .notAFile:
                if let news = try? await submoduleNews(file.path, since: base) { return .message(news) }
                return .message(Self.message(for: .notAFile))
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

    /// What one commit changed in a file.
    private func load(_ file: ChangedFile, at revision: FileRevision) async throws -> LoadedFile {
        var old = FileContent.text(TextLines("")), new = old
        if file.status != .added, let parent = revision.parent { old = try await content(of: file.oldPath ?? file.path, at: parent) }
        if file.status != .deleted { new = try await content(of: file.path, at: revision.commit) }
        guard case .text(let before) = old else { return .message(Self.message(for: old)) }
        guard case .text(let after) = new else { return .message(Self.message(for: new)) }
        guard let parent = revision.parent, file.status != .added, file.status != .deleted else {
            return .diff(FileDiff(old: before, new: after, hunks: [Hunk(old: 0..<before.count, new: 0..<after.count)].filter { !$0.old.isEmpty || !$0.new.isEmpty }))
        }
        let output = try await run([
            "--literal-pathspecs", "diff", "-U0", "--inter-hunk-context=0", "-M", "--no-relative",
            "--no-color", "--no-ext-diff", "--no-textconv", parent, revision.commit, "--",
        ] + [file.oldPath, file.path].compactMap { $0 })
        let diff = FileDiff(old: before, new: after, hunks: FileDiff.parseHunks(output))
        return .diff(diff.isConsistent ? diff : FileDiff(old: before, new: after, hunks: diff.commonEnvelope()))
    }

    /// The file as it is now, without asking git: if it did change, the next refresh finds it and loads its diff.
    private func loadUnchanged(_ file: ChangedFile, _ readWorkingFile: (URL) throws -> FileContent) throws -> LoadedFile {
        do {
            switch try readWorkingFile(layout.root.appendingPathComponent(file.path)) {
            case .text(let lines): return .diff(FileDiff(old: lines, new: lines, hunks: []))
            case let other: return .message(Self.message(for: other))
            }
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ENOTDIR {
            return .message(Self.missingMessage)
        }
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

    /// nil when it is no submodule.
    private func submoduleNews(_ path: String, since base: String) async throws -> String? {
        let fields = Self.text(try await run(["--literal-pathspecs", "ls-tree", base, "--", path])).split(whereSeparator: \.isWhitespace)
        guard fields.count > 2, fields[0] == "160000", let commit = try await repository(path).headCommit() else { return nil }
        return commit == fields[2] ? "This submodule has changes of its own. Open it in a window to see them."
            : "This submodule moved from \(fields[2].prefix(7)) to \(commit.prefix(7))."
    }

    private func oldContent(of file: ChangedFile, since base: String) async throws -> FileContent {
        try await content(of: file.oldPath ?? file.path, at: base)
    }

    private func content(of path: String, at base: String) async throws -> FileContent {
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

    static func message(for content: FileContent) -> String {
        switch content {
        case .binary: "Binary file"
        case .tooLarge(let bytes):
            "File is too large to show (\(String(format: "%.1f", (Double(bytes) / 1_048_576 * 10).rounded(.up) / 10)) MB)"
        case .notAFile: "Not a regular file"
        case .text: ""
        }
    }
}
