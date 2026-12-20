import Foundation

public struct SearchMatch: Equatable, Sendable {
    public let path: String
    /// 1-based.
    public let line: Int
    /// The line, cut around its first match when it is very long.
    public let text: String

    public init(path: String, line: Int, text: String) {
        self.path = path
        self.line = line
        self.text = text
    }
}

/// How and where to search.
public struct SearchOptions: Equatable, Sendable {
    public var matchesCase = false, wholeWords = false, isRegex = false
    /// Such as `*.ts, !*.test.ts`; empty for all files.
    public var mask = ""
    /// Only below this folder; empty for the whole project.
    public var folder = ""
    public init() {}

    private var masks: [String] { mask.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "!" } }
    private var root: String { folder.split(separator: "/").joined(separator: "/") }

    public func accepts(_ path: String) -> Bool {
        guard root.isEmpty || path.hasPrefix(root + "/") else { return false }
        let name = (path as NSString).lastPathComponent
        func fits(_ mask: String) -> Bool { fnmatch(mask, name, FNM_CASEFOLD) == 0 }
        let included = masks.filter { !$0.hasPrefix("!") }
        return (included.isEmpty || included.contains(where: fits)) && !masks.contains { $0.hasPrefix("!") && fits(String($0.dropFirst())) }
    }

    /// The same for git; empty for everything.
    var pathspecs: [String] {
        guard !masks.isEmpty || !root.isEmpty else { return [] }
        let folder = root.isEmpty ? "" : root.replacing(/[\\*?\[\]]/) { "\\" + $0.output } + "/"
        let included = masks.filter { !$0.hasPrefix("!") }
        return (included.isEmpty ? ["*"] : included).map { ":(top,glob,icase)\(folder)**/\($0)" }
            + masks.filter { $0.hasPrefix("!") }.map { ":(top,exclude,glob,icase)**/\($0.dropFirst())" }
    }
}

/// What the user typed, as it is searched for: its first line. Without options, case counts only with a capital letter in it.
public struct SearchQuery: Equatable, Sendable {
    public let text: String
    public let matchesCase: Bool
    let wholeWords: Bool
    let isRegex: Bool

    /// nil when there is nothing to search for.
    public init?(_ typed: String, options: SearchOptions? = nil) {
        text = String(typed.prefix { !$0.isNewline })
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }
        matchesCase = options?.matchesCase ?? text.contains(where: \.isUppercase)
        wholeWords = options?.wholeWords ?? false
        isRegex = options?.isRegex ?? false
    }

    /// The matches in a line that a search found, for emphasis.
    public func ranges(in line: String) -> [Range<String.Index>] {
        if isRegex || wholeWords {
            let inner = isRegex ? text : NSRegularExpression.escapedPattern(for: text)
            let pattern = wholeWords ? "(?<!\\w)(?:\(inner))(?!\\w)" : inner
            guard let regex = try? NSRegularExpression(pattern: pattern, options: matchesCase ? [] : .caseInsensitive) else { return [] }
            return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { $0.range.length > 0 ? Range($0.range, in: line) : nil }
        }
        var found: [Range<String.Index>] = []
        var start = line.startIndex
        while let range = line.range(of: text, options: matchesCase ? .literal : [.literal, .caseInsensitive], range: start..<line.endIndex) {
            found.append(range)
            start = range.upperBound
        }
        return found
    }
}

extension GitClient {
    /// Lines of tracked and untracked files that contain `text`, in the order of their paths. Ignored files are left out
    /// unless they are tracked. Git is ended at `limit` matches, so a caller that wants to know whether there are more
    /// asks for one more than it shows.
    public func search(_ text: String, options: SearchOptions? = nil, limit: Int = 500) async throws -> [SearchMatch] {
        guard let query = SearchQuery(text, options: options), limit > 0 else { return [] }
        // `--untracked` leaves out every ignored file, also the tracked ones; those are searched by name.
        async let others = grep(query, ["--untracked", "--exclude-standard"], only: options?.pathspecs ?? [], limit: limit)
        var ignored: [SearchMatch] = []
        for batch in Self.batches(try await trackedIgnoredFiles().filter { options?.accepts($0) ?? true }) {
            ignored += try await grep(query, paths: batch, limit: limit - ignored.count)
            if ignored.count >= limit { break }
        }
        return Self.merge(try await others, ignored, limit: limit)
    }

    private func grep(_ query: SearchQuery, _ scope: [String] = [], only pathspecs: [String] = [], paths: ArraySlice<String> = [], limit: Int) async throws -> [SearchMatch] {
        // The fixed options undo what the user's git config could change in the output.
        let arguments = (pathspecs.isEmpty ? ["--literal-pathspecs"] : []) + ["grep"] + scope
            + ["--no-recurse-submodules", "--no-color", "--full-name", "--column", "-I", "-n", "-z", query.isRegex ? "-P" : "-F"]
            + (query.matchesCase ? [] : ["-i"]) + (query.wholeWords ? ["-w"] : []) + ["-e", query.text, "--"] + pathspecs + paths
        // In the C locale `-i` knows only ASCII letters. Exit status 1 means no match.
        return try await stream(arguments, environment: ["LC_ALL": "", "LC_CTYPE": "en_US.UTF-8"], allowedExitCodes: [0, 1],
                                into: GrepParser(limit: limit, matchBytes: query.text.utf8.count)) { $0.take($1) }.matches
    }

    /// JavaScript and TypeScript files with one of `names` as a whole word, without the ignored ones.
    func scriptFiles(containing names: [String]) async throws -> [String] {
        let arguments = ["grep", "--untracked", "--exclude-standard", "--no-recurse-submodules", "--no-color", "--full-name", "-I", "-l", "-z", "-w", "-F"]
            + names.flatMap { ["-e", $0] } + ["--"] + ["js", "jsx", "mjs", "cjs", "ts", "mts", "cts", "tsx"].map { "*.\($0)" }
        let output = try await stream(arguments, allowedExitCodes: [0, 1], into: Data()) { data, piece in
            data.append(piece)
            return true
        }
        return output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    private func trackedIgnoredFiles() async throws -> [String] {
        let output = try await stream(["ls-files", "-z", "-c", "-i", "--exclude-standard"], allowedExitCodes: [0], into: Data()) { data, piece in
            data.append(piece)
            return true
        }
        var paths: [String] = []
        // A file in a conflict is listed once per version.
        for path in output.split(separator: 0).map({ String(decoding: $0, as: UTF8.self) }) where path != paths.last { paths.append(path) }
        return paths
    }

    private func stream<State: Sendable>(_ arguments: [String], environment: [String: String] = [:], allowedExitCodes: Set<Int32>, into initial: State,
                                         take: @escaping @Sendable (inout State, Data) -> Bool) async throws -> State {
        do {
            let result = try await ProcessStream.run(Self.process(arguments, in: layout.root, environment: environment), into: initial, take: take)
            if let status = result.status, !allowedExitCodes.contains(status) { throw GitError(status: status, errors: result.errors) }
            return result.state
        } catch let error where error is CancellationError || error is GitError {
            throw error
        } catch {
            throw GitError(message: error.localizedDescription)
        }
    }

    /// Both lists are in the byte order of their paths, as git gives them, and have no path in common.
    private static func merge(_ a: [SearchMatch], _ b: [SearchMatch], limit: Int) -> [SearchMatch] {
        if b.isEmpty { return a }
        var merged: [SearchMatch] = []
        var (i, j) = (0, 0)
        while merged.count < limit, i < a.count || j < b.count {
            if j == b.count || i < a.count && !b[j].path.utf8.lexicographicallyPrecedes(a[i].path.utf8) {
                merged.append(a[i])
                i += 1
            } else {
                merged.append(b[j])
                j += 1
            }
        }
        return merged
    }

    /// Splits paths so that no process gets more argument bytes than the system allows (1 MB, with the environment).
    static func batches(_ paths: [String], bytes limit: Int = 200_000) -> [ArraySlice<String>] {
        var batches: [ArraySlice<String>] = []
        var start = 0
        var size = 0
        for (index, path) in paths.enumerated() {
            // Each argument also costs its end and a pointer.
            let cost = path.utf8.count + 9
            if size + cost > limit, index > start {
                batches.append(paths[start..<index])
                start = index
                size = 0
            }
            size += cost
        }
        if start < paths.count { batches.append(paths[start...]) }
        return batches
    }
}

/// Reads `path NUL line NUL column NUL text LF` records that arrive in pieces. Of a long line only the part around the match is kept.
struct GrepParser: Sendable {
    private enum Field { case path, line, column, text }

    private static let shownBefore = 100
    private static let shownLength = 300
    // Enough bytes for the shown characters, also when they are accented or emoji.
    private static let keptBefore = 1200
    private static let keptAfter = 3600

    private let limit: Int
    private let matchBytes: Int
    private(set) var matches: [SearchMatch] = []
    private var field = Field.path
    private var held: [UInt8] = []
    private var path = ""
    private var line = 0
    /// Byte offset of the match in the line.
    private var matchStart = 0
    /// How many bytes of the line have passed, kept or not.
    private var position = 0

    var isFull: Bool { matches.count >= limit }
    var heldBytes: Int { held.count }

    init(limit: Int, matchBytes: Int) {
        self.limit = limit
        self.matchBytes = matchBytes
    }

    /// Returns whether more output is wanted.
    @discardableResult
    mutating func take(_ output: Data) -> Bool {
        output.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var rest = bytes[...]
            while !isFull, !rest.isEmpty {
                let end = Self.index(of: field == .text ? 0x0A : 0, in: rest)
                hold(rest[..<(end ?? rest.endIndex)])
                guard let end else { return }
                finishField()
                rest = rest[(end + 1)...]
            }
        }
        return !isFull
    }

    private static func index(of byte: UInt8, in bytes: Slice<UnsafeRawBufferPointer>) -> Int? {
        let part = UnsafeRawBufferPointer(rebasing: bytes)
        guard let start = part.baseAddress, let found = memchr(start, Int32(byte), part.count) else { return nil }
        return bytes.startIndex + (UnsafeRawPointer(found) - start)
    }

    private var keptFrom: Int { max(0, matchStart - Self.keptBefore) }

    private mutating func hold(_ bytes: Slice<UnsafeRawBufferPointer>) {
        guard field == .text else {
            held += bytes
            return
        }
        let lower = max(position, keptFrom)
        let upper = min(position + bytes.count, matchStart + matchBytes + Self.keptAfter)
        if lower < upper { held += bytes[(bytes.startIndex + lower - position)..<(bytes.startIndex + upper - position)] }
        position += bytes.count
    }

    private mutating func finishField() {
        let value = held
        held = []
        func number() -> Int { Int(String(decoding: value, as: UTF8.self)) ?? 1 }
        switch field {
        case .path:
            path = String(decoding: value, as: UTF8.self)
            field = .line
        case .line:
            line = number()
            field = .column
        case .column:
            matchStart = max(0, number() - 1)
            position = 0
            field = .text
        case .text:
            matches.append(SearchMatch(path: path, line: line, text: shownText(value[...])))
            field = .path
        }
    }

    private func shownText(_ kept: ArraySlice<UInt8>) -> String {
        var kept = kept
        let isWholeEnd = keptFrom + kept.count == position
        if isWholeEnd, kept.last == 0x0D { kept = kept.dropLast() }
        let split = min(kept.count, matchStart - keptFrom)
        var before = kept.prefix(split)
        var after = kept.dropFirst(split)
        func isContinuation(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }
        // The kept part may begin and end in the middle of a character.
        if keptFrom > 0 { before = before.drop(while: isContinuation) }
        if !isWholeEnd, let start = after.lastIndex(where: { !isContinuation($0) }) { after = after[..<start] }

        let head = String(decoding: before, as: UTF8.self)
        let tail = String(decoding: after, as: UTF8.self)
        if keptFrom == 0, isWholeEnd, head.count + tail.count <= Self.shownLength { return head + tail }
        let shownHead = head.suffix(Self.shownBefore)
        let shownTail = tail.prefix(max(Self.shownLength - shownHead.count, matchBytes + Self.shownBefore))
        let cutsHead = keptFrom > 0 || shownHead.count < head.count
        let cutsTail = !isWholeEnd || shownTail.count < tail.count
        return (cutsHead ? "\u{2026}" : "") + shownHead + shownTail + (cutsTail ? "\u{2026}" : "")
    }
}
