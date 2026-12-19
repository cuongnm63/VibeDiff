import Foundation

/// What goes along with a message so that Claude knows what the user looks at. Paths are from the top of the repository.
public enum ChatContext: Equatable, Sendable {
    case openFile(path: String, isDeleted: Bool)
    /// Lines from 1. `isOld`: of the version before the changes, which is not on disk.
    case selection(path: String, lines: ClosedRange<Int>, isOld: Bool, text: String)

    public var path: String {
        switch self {
        case .openFile(let path, _), .selection(let path, _, _, _): path
        }
    }

    /// `src/cart.ts` or `src/cart.ts:12-18`.
    public var title: String {
        guard case .selection(_, let lines, _, _) = self else { return path }
        return "\(path):\(lines.lowerBound)" + (lines.count > 1 ? "-\(lines.upperBound)" : "")
    }

    /// Characters of a selection that are sent; Claude can read the rest.
    static let textLimit = 20_000

    /// In the tags that Claude Code's editor extensions use for the same.
    private var block: String {
        switch self {
        case .openFile(let path, let isDeleted):
            return "<ide_opened_file>The user \(isDeleted ? "looks at the deleted file" : "has the file") \(path)\(isDeleted ? "" : " open") in the editor. "
                + "This may or may not be related to the message.</ide_opened_file>"
        case .selection(let path, let lines, let isOld, let text):
            let place = lines.count > 1 ? "lines \(lines.lowerBound) to \(lines.upperBound)" : "line \(lines.lowerBound)"
            let shown = text.count > Self.textLimit ? text.prefix(Self.textLimit) + "\n[cut here]" : text[...]
            return "<ide_selection>The message is about \(place) of \(path)\(isOld ? ", in the version before the changes" : ""):\n\(shown)\n</ide_selection>"
        }
    }

    /// After the message, so that a list of conversations still begins with the user's words.
    static func append(_ contexts: [ChatContext], to message: String) -> String {
        ([message] + contexts.map(\.block)).joined(separator: "\n\n")
    }

    /// The message as it was typed.
    static func stripped(from text: String) -> String {
        guard text.hasSuffix("</ide_opened_file>") || text.hasSuffix("</ide_selection>") else { return text }
        let starts = ["\n\n<ide_opened_file>", "\n\n<ide_selection>"].compactMap { text.range(of: $0)?.lowerBound }
        return starts.min().map { String(text[..<$0]) } ?? text
    }
}
