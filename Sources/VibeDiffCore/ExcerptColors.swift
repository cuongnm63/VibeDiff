import Foundation

/// The colors of single lines of a file, as the editor shows them: what a line means can depend on those above it.
public enum ExcerptColors {
    /// From the text of the line alone, until the file was read.
    public static func spans(ofLine text: String, path: String) -> [TokenSpan] { spans(of: TextLines(text), path: path, lines: [0])[0] ?? [] }

    /// By line from 0, for those that still have the text they were found with.
    public static func spans(of file: URL, path: String, lines: [Int: String]) -> [Int: [TokenSpan]] {
        guard case .text(let text)? = try? FileContent.load(file) else { return [:] }
        return spans(of: text, path: path, lines: lines.filter { $0.key >= 0 && $0.key < text.count && text[$0.key] == $0.value }.keys.sorted())
    }

    private static func spans(of text: TextLines, path: String, lines: [Int]) -> [Int: [TokenSpan]] {
        guard text.count > 0, !lines.isEmpty else { return [:] }
        if let language = Language(path: path) {
            guard let tree = SyntaxTree(text, language: language) else { return [:] }
            return Dictionary(uniqueKeysWithValues: lines.map { ($0, tree.spans(in: $0..<($0 + 1))[0]) })
        }
        guard let colors = LineColors.Kind(path: path, firstLine: text[0]).flatMap({ LineColors(text, kind: $0) }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: lines.map { ($0, colors.spans(in: $0..<($0 + 1)).first ?? []) })
    }
}
