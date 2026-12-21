import Foundation

/// What goes along with a message so that Claude knows what the user looks at. Paths are from the top of the repository.
public enum ChatContext: Equatable, Sendable {
    case openFile(path: String, isDeleted: Bool)
    /// Chosen by hand, so the message is about it.
    case file(path: String, isDeleted: Bool)
    /// Lines from 1. `version`: which one, when it is not the file on disk.
    case selection(path: String, lines: ClosedRange<Int>, version: String?, text: String)
    /// Goes as a content block of its own, not in the text.
    case image(ChatImage)

    /// Empty for a picture.
    public var path: String {
        switch self {
        case .openFile(let path, _), .file(let path, _), .selection(let path, _, _, _): path
        case .image: ""
        }
    }

    /// `src/cart.ts`, `src/cart.ts:12-18` or the name of a picture.
    public var title: String {
        switch self {
        case .selection(let path, let lines, _, _): "\(path):\(lines.lowerBound)" + (lines.count > 1 ? "-\(lines.upperBound)" : "")
        case .image(let image): image.name
        case .openFile, .file: path
        }
    }

    static func images(in contexts: [ChatContext]) -> [ChatImage] {
        contexts.compactMap { if case .image(let image) = $0 { image } else { nil } }
    }

    /// Characters of a selection that are sent; Claude can read the rest.
    static let textLimit = 20_000

    /// In the tags that Claude Code's editor extensions use, and one like them for a chosen file.
    private var block: String? {
        switch self {
        case .image: return nil
        case .openFile(let path, let isDeleted):
            return "<ide_opened_file>The user \(isDeleted ? "looks at the deleted file" : "has the file") \(path)\(isDeleted ? "" : " open") in the editor. "
                + "This may or may not be related to the message.</ide_opened_file>"
        case .file(let path, let isDeleted):
            return "<ide_attached_file>The message refers to the \(isDeleted ? "deleted file" : "file") \(path).</ide_attached_file>"
        case .selection(let path, let lines, let version, let text):
            let place = lines.count > 1 ? "lines \(lines.lowerBound) to \(lines.upperBound)" : "line \(lines.lowerBound)"
            let shown = text.count > Self.textLimit ? text.prefix(Self.textLimit) + "\n[cut here]" : text[...]
            return "<ide_selection>The message is about \(place) of \(path)\(version.map { ", in \($0)" } ?? ""):\n\(shown)\n</ide_selection>"
        }
    }

    /// After the message, so that a list of conversations still begins with the user's words.
    static func append(_ contexts: [ChatContext], to message: String) -> String {
        ((message.isEmpty ? [] : [message]) + contexts.compactMap(\.block)).joined(separator: "\n\n")
    }

    /// The message as it was typed.
    static func stripped(from text: String) -> String {
        let tags = ["ide_opened_file", "ide_attached_file", "ide_selection"]
        guard tags.contains(where: { text.hasSuffix("</\($0)>") }) else { return text }
        // A message of pictures alone has no text before them.
        if tags.contains(where: { text.hasPrefix("<\($0)>") }) { return "" }
        let starts = tags.compactMap { text.range(of: "\n\n<\($0)>")?.lowerBound }
        return starts.min().map { String(text[..<$0]) } ?? text
    }
}
