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

/// What the user typed, as it is searched for: its first line, and case counts only with a capital letter in it.
public struct SearchQuery: Equatable, Sendable {
    public let text: String
    public let matchesCase: Bool

    /// nil when there is nothing to search for.
    public init?(_ typed: String) {
        text = String(typed.prefix { !$0.isNewline })
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }
        matchesCase = text.contains(where: \.isUppercase)
    }

    /// The matches in a line that a search found, for emphasis.
    public func ranges(in line: String) -> [Range<String.Index>] {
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
    /// Lines of tracked and untracked files that contain `text`, in the order of their paths; ignored files are left out.
    /// Git is ended at `limit` matches, so a caller that wants to know whether there are more asks for one more than it shows.
    public func search(_ text: String, limit: Int = 500) async throws -> [SearchMatch] {
        guard let query = SearchQuery(text), limit > 0 else { return [] }
        // The fixed options undo what the user's git config could change in the output.
        let arguments = ["grep", "--untracked", "--exclude-standard", "--no-recurse-submodules", "--no-color", "--full-name", "--column",
                         "-I", "-n", "-z", "-F"] + (query.matchesCase ? [] : ["-i"]) + ["-e", query.text]
        // In the C locale `-i` knows only ASCII letters.
        let process = Self.process(arguments, in: layout.root, environment: ["LC_ALL": "", "LC_CTYPE": "en_US.UTF-8"])
        let result: (state: GrepParser, status: Int32?, errors: Data)
        do {
            result = try await ProcessStream.run(process, into: GrepParser(limit: limit, matchBytes: query.text.utf8.count)) { $0.take($1) }
        } catch let error as CancellationError {
            throw error
        } catch {
            throw GitError(message: error.localizedDescription)
        }
        // Exit status 1 means no match.
        if let status = result.status, status > 1 { throw GitError(status: status, errors: result.errors) }
        return result.state.matches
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
