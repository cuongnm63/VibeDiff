import Foundation

/// What VibeDiff puts in Claude Code's input for a file or for selected code: a mention of the file on disk, or the code itself.
public enum ClaudeMention {
    /// Characters of a selection that are pasted; Claude can read the rest.
    static let textLimit = 20_000

    /// `@src/cart.ts `; a path with a space is quoted.
    public static func file(_ path: String) -> String {
        "@" + quoted(path) + " "
    }

    /// `@src/cart.ts#L12-18 ` for the file on disk; other versions go as their text.
    public static func selection(path: String, lines: ClosedRange<Int>, version: String?, text: String) -> String {
        let range = lines.count > 1 ? "#L\(lines.lowerBound)-\(lines.upperBound)" : "#L\(lines.lowerBound)"
        guard let version else { return "@" + quoted(path) + range + " " }
        let place = lines.count > 1 ? "lines \(lines.lowerBound) to \(lines.upperBound)" : "line \(lines.lowerBound)"
        let shown = text.count > textLimit ? text.prefix(textLimit) + "\n[cut here]" : text[...]
        return "\(place) of \(path), in \(version):\n```\n\(shown)\n```\n"
    }

    private static func quoted(_ path: String) -> String {
        path.contains(where: \.isWhitespace) ? "\"\(path)\"" : path
    }
}
