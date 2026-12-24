import Foundation
internal import CTreeSitter

/// What makes a line a comment. Without `close` it goes to the end of the line.
public struct CommentMarks: Equatable, Sendable {
    public let open: String, close: String?

    public init(_ open: String, _ close: String? = nil) { (self.open, self.close) = (open, close) }

    public static let slashes = CommentMarks("//"), hash = CommentMarks("#"), dashes = CommentMarks("--")
    public static let block = CommentMarks("/*", "*/"), markup = CommentMarks("<!--", "-->"), jsx = CommentMarks("{/*", "*/}")

    /// nil for a language without comments, or one VibeDiff does not know. `line` counts where languages are mixed.
    public init?(path: String, line: Int = 0, in text: TextLines, tree: SyntaxTree? = nil) {
        if let language = Language(path: path) {
            self = language == .css ? .block : tree?.isBetweenTags(line: line, of: text) == true ? .jsx : .slashes
            return
        }
        if LineColors.Kind(path: path, firstLine: text.count > 0 ? text[0] : "") != nil { self = .hash; return }
        let name = (path as NSString).lastPathComponent.lowercased(), end = (name as NSString).pathExtension
        if name == "dockerfile" || name.hasPrefix("dockerfile.") || name == "makefile" || name == "gemfile" || name == "codeowners" || name == ".npmrc" || name == ".editorconfig" || (name.hasPrefix(".") && name.hasSuffix("ignore")) {
            self = .hash
            return
        }
        switch end {
        case "swift", "java", "kt", "kts", "go", "rs", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs", "php", "dart", "scala", "groovy", "gradle", "less", "sass", "styl", "proto", "prisma", "sol", "zig": self = .slashes
        case "py", "rb", "toml", "conf", "graphql", "gql", "pl", "r", "ex", "exs", "tf", "mk", "cmake", "ps1", "properties", "dockerfile": self = .hash
        case "sql", "lua", "hs": self = .dashes
        case "html", "htm", "xml", "svg", "md", "mdx", "markdown", "plist", "vue", "svelte", "astro": self = ["html", "htm", "vue", "svelte", "astro"].contains(end) ? Self.section(line, in: text) : .markup
        default: return nil
        }
    }

    /// Inside `<script>` and `<style>` their own comments count.
    private static func section(_ line: Int, in text: TextLines) -> CommentMarks {
        for above in stride(from: min(line, text.count) - 1, through: 0, by: -1) {
            let content = text[above].drop { $0 == " " || $0 == "\t" }.lowercased()
            if content.contains("</script") || content.contains("</style") { return .markup }
            if content.hasPrefix("<script") { return .slashes }
            if content.hasPrefix("<style") { return content.contains("scss") || content.contains("less") ? .slashes : .block }
        }
        return .markup
    }

    // The end of a comment inside another one would end that too early.
    private func hidden(_ text: Substring) -> String { close.map { text.replacingOccurrences(of: Self.ending($0), with: Self.split($0)) } ?? String(text) }
    private func shown(_ text: Substring) -> String { close.map { text.replacingOccurrences(of: Self.split($0), with: Self.ending($0)) } ?? String(text) }
    private static func ending(_ close: String) -> String { close == "*/}" ? "*/" : close }
    private static func split(_ close: String) -> String { close == "-->" ? "-- >" : "* /" }

    func isAround(_ text: Substring) -> Bool {
        guard text.hasPrefix(open) else { return false }
        guard let close else { return true }
        return text.count >= open.count + close.count && text.hasSuffix(close) && !text.dropFirst(open.count).dropLast(close.count).contains(Self.ending(close))
    }

    func adding(to text: Substring) -> String { open + " " + hidden(text) + (close.map { " " + $0 } ?? "") }

    func removing(from text: Substring) -> (text: String, cut: Int) {
        var inner = text.dropFirst(open.count), cut = open.utf8.count
        if inner.first == " " { inner = inner.dropFirst(); cut += 1 }
        if let close {
            inner = inner.dropLast(close.count)
            if inner.last == " " { inner = inner.dropLast() }
        }
        return (shown(inner), cut)
    }
}

extension TextLines {
    /// Makes comments of the lines, or takes the marks away when all of them are comments. `selection` is where it is afterwards.
    public func togglingComments(_ lines: ClosedRange<Int>, _ marks: CommentMarks, selection: Range<Int>) -> (edit: TextEdit, selection: Range<Int>)? {
        guard lines.lowerBound >= 0, lines.upperBound < count else { return nil }
        func split(_ line: Int) -> (indent: Substring, code: Substring, tail: Substring) {
            let content = self[line], indent = content.prefix { $0 == " " || $0 == "\t" }, rest = content[indent.endIndex...]
            let end = rest.lastIndex { $0 != " " && $0 != "\t" }.map { rest.index(after: $0) } ?? rest.startIndex
            return (indent, rest[..<end], rest[end...])
        }
        let parts = lines.map(split), full = parts.filter { !$0.code.isEmpty }
        // Between tags, `//` stands for a comment only where one was before.
        let found = [marks, marks == .jsx ? .slashes : .jsx].first { mark in
            (mark != .jsx || marks == .slashes || marks == .jsx) && !full.isEmpty && full.allSatisfy { mark.isAround($0.code) }
        }
        let column = full.map { $0.indent.utf8.count }.min() ?? 0
        var made: [String] = [], from = selection.lowerBound, to = selection.upperBound, growth = 0
        for (line, part) in zip(lines, parts) {
            let content = self[line], start = byteOffset(ofLine: line), length = content.utf8.count
            var new = String(content), at = part.indent.utf8.count, shift = 0
            if part.code.isEmpty {
                if full.isEmpty, lines.count == 1 {
                    new = part.indent + marks.adding(to: "")
                    (at, shift) = (part.indent.utf8.count, marks.open.utf8.count + 1)
                }
            } else if let found {
                let (text, cut) = found.removing(from: part.code)
                new = part.indent + text + part.tail
                shift = -cut
            } else {
                let indent = part.indent.utf8.prefix(column), rest = content.utf8.dropFirst(column).dropLast(part.tail.utf8.count)
                new = String(Substring(indent)) + marks.adding(to: Substring(rest)) + part.tail
                (at, shift) = (column, marks.open.utf8.count + 1)
            }
            func moved(_ offset: Int, _ isStart: Bool) -> Int {
                let place = offset - start
                let stays = place < at || (place == at && isStart && !selection.isEmpty)
                return start + growth + (stays ? place : Swift.min(Swift.max(at, place + shift), new.utf8.count))
            }
            if (start...(start + length)).contains(selection.lowerBound) { from = moved(selection.lowerBound, true) }
            if (start...(start + length)).contains(selection.upperBound) { to = moved(selection.upperBound, false) }
            made.append(new)
            growth += new.utf8.count - length
        }
        let start = byteOffset(ofLine: lines.lowerBound), end = utf8Offset(line: lines.upperBound, utf16Offset: .max)
        if selection.upperBound > end { to = selection.upperBound + growth }
        let edit = TextEdit(range: start..<end, text: made.joined(separator: newline))
        return edit.text == string(inUTF8: start..<end) ? nil : (edit, from..<Swift.max(from, to))
    }
}

extension SyntaxTree {
    /// Whether what the line begins with is a child of a JSX element, where `//` would be text.
    func isBetweenTags(line: Int, of lines: TextLines) -> Bool {
        guard lines == text, line < text.count, let first = text[line].utf8.firstIndex(where: { $0 != 0x20 && $0 != 0x09 }) else { return false }
        let content = text[line], offset = UInt32(text.byteOffset(ofLine: line) + content.utf8.distance(from: content.startIndex, to: first))
        return withCopy { tree in
            var node = ts_node_descendant_for_byte_range(ts_tree_root_node(tree), offset, offset + 1)
            while !ts_node_is_null(node) {
                let kind = String(cString: ts_node_type(node))
                if kind == "jsx_text" { return true }
                if ts_node_start_byte(node) < offset { return kind == "jsx_element" || kind == "jsx_fragment" }
                node = ts_node_parent(node)
            }
            return false
        }
    }
}
