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

    /// Anyone can have written it: without what a terminal would take as a key.
    private static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0 == "\n" ? $0 : CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }))
    }

    /// A thread, for the user to say what Claude should do about it.
    public static func thread(_ thread: PullRequestThread, of pull: PullRequestDetails) -> String {
        let lines = thread.spot.lines, place = lines.count > 1 ? "lines \(lines.lowerBound) to \(lines.upperBound)" : "line \(lines.lowerBound)"
        let said = plain(thread.comments.map { "\($0.author): \($0.body)" }.joined(separator: "\n\n")), cut = said.count > textLimit ? said.prefix(textLimit) + "\n[cut here]" : said[...]
        return "Review comment on \(place) of \(plain(thread.spot.path)) in \(pull.id.service.request) \(pull.id.label):\n```\n\(cut)\n```\n"
    }

    /// Not sent: the user says what Claude should do with it.
    public static func pullRequest(_ pull: PullRequestDetails) -> String {
        func plain(_ text: String) -> String { Self.plain(text).replacingOccurrences(of: "\n", with: " ") }
        let service = pull.id.service, title = plain(String(pull.summary.title.prefix(200)))
        return "Review \(service.request) \(pull.id.label) \u{201C}\(title)\u{201D} (\(plain(pull.headBranch)) into \(plain(pull.baseBranch))), \(plain(pull.url.absoluteString)) "
    }

    /// For a command of the user's own that reads the issue itself: `/linear-task TEA-12: Round the total`, in one line, or Claude Code would not take it as a command.
    public static func issue(_ issue: LinearIssue, for command: String) -> String {
        plain("\(command) \(issue.number): \(issue.title.prefix(300))").replacingOccurrences(of: "\n", with: " ")
    }

    /// For the user to say what Claude should do about it.
    public static func issue(_ details: LinearDetails) -> String {
        func line(_ text: String) -> String { plain(text).replacingOccurrences(of: "\n", with: " ") }
        let issue = details.issue, head = "Linear issue \(line(issue.number)) \u{201C}\(line(String(issue.title.prefix(300))))\u{201D}, \(line(issue.url.absoluteString))"
        let body = plain(details.body).trimmingCharacters(in: .whitespacesAndNewlines), cut = body.count > textLimit ? body.prefix(textLimit) + "\n[cut here]" : body[...]
        guard !body.isEmpty else { return head + " " }
        // Longer than any in the text, which would end it.
        let fence = String(repeating: "`", count: max(3, (body.matches(of: /`+/).map(\.0.count).max() ?? 0) + 1))
        return "\(head):\n\(fence)\n\(cut)\n\(fence)\n"
    }

    private static func quoted(_ path: String) -> String {
        path.contains(where: \.isWhitespace) ? "\"\(path)\"" : path
    }
}
