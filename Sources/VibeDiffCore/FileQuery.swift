import Foundation

/// What was typed to find a file by its name, with a line number if it ends in `:42`.
public struct FileQuery: Sendable {
    public let line: Int?
    private let words: [String]
    fileprivate let keys: [[UInt8]]

    /// nil when there is nothing to look for.
    public init?(_ text: String) {
        let (text, line) = Self.splitPosition(text.trimmingCharacters(in: .whitespaces))
        words = text.split(whereSeparator: \.isWhitespace).map { String($0.hasPrefix("./") ? $0.dropFirst(2) : $0) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        self.line = line
        keys = words.map { Array(Self.folded($0).utf8) }
    }

    /// `cart.ts:42:7`, as compilers print it, or `cart.ts:` before the number is typed.
    static func splitPosition(_ text: String) -> (name: String, line: Int?) {
        var text = text
        var numbers: [Int] = []
        while numbers.count < 2, let colon = text.lastIndex(of: ":") {
            let end = text[text.index(after: colon)...]
            guard end.isEmpty && numbers.isEmpty || Int(end).map({ $0 > 0 }) == true else { break }
            if let number = Int(end) { numbers.insert(number, at: 0) }
            text = String(text[..<colon])
        }
        return (text, numbers.first)
    }

    /// Without case and accents; `đ` is a letter of its own for the system.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "đ", with: "d")
    }

    /// Where the words are in a name and its folder.
    public func marks(name: String, folder: String) -> FilterMatch {
        var inName: [NSRange] = [], inFolder: [NSRange] = []
        for word in words {
            if let match = FilterMatch.filter([(name, folder)], by: word).first {
                inName += match.titleRanges
                inFolder += match.detailRanges
            } else if !word.contains("/") {
                inName += Self.scattered(word, in: name)
            }
        }
        return FilterMatch(index: 0, titleRanges: inName, detailRanges: inFolder)
    }

    private static func scattered(_ word: String, in name: String) -> [NSRange] {
        var ranges: [NSRange] = []
        var rest = name.startIndex
        for letter in word {
            guard let found = name[rest...].firstIndex(where: { folded(String($0)) == folded(String(letter)) }) else { return [] }
            ranges.append(NSRange(found..<name.index(after: found), in: name))
            rest = name.index(after: found)
        }
        return ranges
    }
}

extension FileTree {
    /// The best first: each word at the start of the name, in the name, in the path, or with its letters scattered over the name.
    /// With `folders`, also those, each ended by a slash.
    @concurrent public func files(matching query: FileQuery, folders: Bool = false, limit: Int) async -> [String] {
        // `depth`: for a folder, which slash in the path of its first file ends it.
        var found: [(score: Int, length: Int, index: Int, depth: Int)] = []
        var folded: [UInt8] = [], before: [UInt8] = []
        let findsFolders = folders && query.line == nil
        for index in 0..<count {
            if index % 4_096 == 0, Task.isCancelled { return [] }
            withPath(index) { path in
                folded.removeAll(keepingCapacity: true)
                if path.contains(where: { $0 >= 0x80 }) {
                    folded.append(contentsOf: FileQuery.folded(String(decoding: path, as: UTF8.self)).utf8)
                } else {
                    for byte in path { folded.append(byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte) }
                }
            }
            if findsFolders {
                // Sorted by path, so a folder is new when the path before is not in it.
                let shared = zip(before, folded).prefix { $0 == $1 }.count
                var name = 0, depth = 0
                for end in folded.indices where folded[end] == 0x2F {
                    depth += 1
                    if end >= shared, let score = Self.score(query, folder: Array(folded[...end]), name: name) { found.append((score, end - name, index, depth)) }
                    name = end + 1
                }
                before = folded
            }
            let name = (folded.lastIndex(of: 0x2F) ?? -1) + 1
            var score = 0
            for key in query.keys {
                guard let rank = Self.rank(key, in: folded, name: name) else { score = -1; break }
                score += rank
            }
            if score >= 0 { found.append((score, folded.count - name, index, 0)) }
        }
        found.sort { ($0.score, $0.length, $0.index, $0.depth) < ($1.score, $1.length, $1.index, $1.depth) }
        return found.prefix(limit).map { entry in
            withPath(entry.index) { path in
                guard entry.depth > 0 else { return String(decoding: path, as: UTF8.self) }
                let end = path.indices.lazy.filter { path[$0] == 0x2F }.dropFirst(entry.depth - 1).first ?? path.count - 1
                return String(decoding: path[...end], as: UTF8.self)
            }
        }
    }

    /// `folder` ends with its slash, which `cart/` finds. One word has to be in its own name, or everything in a folder would be found with it.
    private static func score(_ query: FileQuery, folder: [UInt8], name: Int) -> Int? {
        var score = 0, isNamed = false
        for key in query.keys {
            guard let rank = rank(key, in: folder, name: name) else { return nil }
            score += rank
            // `src/cart` begins before the name and ends in it.
            if rank != 2 || find(key, in: folder, from: max(0, name - key.count + 1)) != nil { isNamed = true }
        }
        // Files does not show those.
        guard isNamed, !folder.split(separator: 0x2F).contains(where: { ProjectModel.editorFolders.contains(String(decoding: $0, as: UTF8.self)) }) else { return nil }
        return score
    }

    private static func find(_ key: [UInt8], in path: [UInt8], from start: Int) -> Int? {
        path.withUnsafeBufferPointer { path in
            guard let found = memmem(path.baseAddress! + start, path.count - start, key, key.count) else { return nil }
            return UnsafeRawPointer(path.baseAddress!).distance(to: UnsafeRawPointer(found))
        }
    }

    private static func rank(_ key: [UInt8], in path: [UInt8], name: Int) -> Int? {
        if let start = find(key, in: path, from: name) ?? find(key, in: path, from: 0) { return start == name ? 0 : start > name ? 1 : 2 }
        var rest = key[...]
        for byte in path[name...] where byte == rest.first { rest = rest.dropFirst() }
        return rest.isEmpty ? 6 : nil
    }
}
