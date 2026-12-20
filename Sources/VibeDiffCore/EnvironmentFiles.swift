import Foundation

/// The `.env` files of a project, also those that git ignores.
public enum EnvironmentFiles {
    private static let sizeLimit = 1_000_000

    public static func isOne(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env")
    }

    /// The colors of one line: there is no grammar for these files.
    public static func spans(in line: Substring) -> [TokenSpan] {
        func span(_ part: Substring, _ kind: TokenKind) -> TokenSpan {
            TokenSpan(utf16Range: line.utf16.distance(from: line.startIndex, to: part.startIndex)..<line.utf16.distance(from: line.startIndex, to: part.endIndex), kind: kind)
        }
        if line.drop(while: \.isWhitespace).first == "#" { return [span(line.drop(while: \.isWhitespace), .comment)] }
        guard let match = line.prefixMatch(of: /\s*(export\s+)?([\w.-]+)\s*=\s*/) else { return [] }
        var spans = [span(match.2, .property)], value = line[match.range.upperBound...]
        if let export = match.1 { spans.insert(span(export.prefix { !$0.isWhitespace }, .keyword), at: 0) }
        if let quote = value.first, "\"'`".contains(quote) {
            let end = value.dropFirst().firstIndex(of: quote).map(value.index(after:)) ?? value.endIndex
            spans.append(span(value[..<end], .string))
            value = value[end...]
            if let comment = value.firstIndex(of: "#") { spans.append(span(value[comment...], .comment)) }
            return spans
        }
        // Only after a blank: `#` can be part of an address or a color.
        let comment = value.firstMatch(of: /\s#/).map { value.index(after: $0.range.lowerBound) }
        if let comment { (spans, value) = (spans + [span(value[comment...], .comment)], value[..<comment]) }
        while value.last?.isWhitespace == true { value.removeLast() }
        if !value.isEmpty { spans.insert(span(value, Double(value) != nil ? .number : ["true", "false", "null"].contains(value.lowercased()) ? .keyword : .string), at: comment == nil ? spans.endIndex : spans.endIndex - 1) }
        return spans
    }

    /// Where a variable is set, from the folder of `path` up to `root`. The value is left out: it can be a secret, and these are shown in a list.
    static func places(of name: String, from path: String, in root: URL) -> [CodePlace] {
        var folder = (path as NSString).deletingLastPathComponent, places: [CodePlace] = []
        while true {
            let url = folder.isEmpty ? root : root.appendingPathComponent(folder)
            for file in ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter({ $0 == ".env" || $0.hasPrefix(".env.") }).sorted(by: comesFirst) {
                for line in lines(of: name, in: url.appendingPathComponent(file)) {
                    places.append(CodePlace(path: folder.isEmpty ? file : folder + "/" + file, line: line, text: name + "=\u{2026}"))
                }
            }
            if folder.isEmpty { return places }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    /// Examples hold no real values.
    private static func comesFirst(_ a: String, _ b: String) -> Bool {
        func isExample(_ name: String) -> Bool { ["example", "sample", "template"].contains { name.contains($0) } }
        return isExample(a) == isExample(b) ? a < b : isExample(b)
    }

    /// From 1.
    private static func lines(of name: String, in file: URL) -> [Int] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true, size.fileSize ?? 0 <= sizeLimit,
              let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap { index, line in
            var rest = line.drop { $0 == " " || $0 == "\t" }
            if rest.hasPrefix("export ") { rest = rest.dropFirst(7).drop { $0 == " " } }
            guard rest.hasPrefix(name) else { return nil }
            return rest.dropFirst(name.count).drop { $0 == " " }.first == "=" ? index + 1 : nil
        }
    }
}
