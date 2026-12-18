import AppKit
import VibeDiffCore

enum ChatLink: Equatable {
    case toggle(itemID: Int), openFile(path: String), web(URL)

    private static let scheme = "vibediff-chat"

    /// nil for anything but the chat's own links and http, https and mailto.
    init?(_ url: URL) {
        switch url.scheme?.lowercased() {
        case Self.scheme:
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            switch url.host() {
            case "toggle":
                guard let id = Int(url.lastPathComponent) else { return nil }
                self = .toggle(itemID: id)
            case "open":
                guard let path = components?.queryItems?.first(where: { $0.name == "path" })?.value, !path.isEmpty else { return nil }
                self = .openFile(path: path)
            default: return nil
            }
        case "http", "https", "mailto": self = .web(url)
        default: return nil
        }
    }

    static func url(_ link: ChatLink) -> URL {
        switch link {
        case .toggle(let id): return URL(string: "\(scheme)://toggle/\(id)")!
        case .openFile(let path):
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&+=#")
            return URL(string: "\(scheme)://open?path=" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))!
        case .web(let url): return url
        }
    }
}

/// The whole conversation in one TextKit 2 view; selectable, not editable. Each chat item owns one run of the text.
final class ChatTextView: NSTextView {
    var onLink: ((ChatLink) -> Void)?

    private struct Entry { let id: Int; var length: Int }
    private var entries: [Entry] = []

    func configure() {
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = true
        backgroundColor = ChatTheme.background
        textContainerInset = NSSize(width: ChatTheme.margin - 5, height: 12)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        linkTextAttributes = [.cursor: NSCursor.pointingHand]
        setAccessibilityLabel("Conversation")
    }

    /// Applies the transcript's changes in order: removals first, then each new or updated item rendered once.
    /// Returns true when the batch did not fit and every item was rendered again.
    @discardableResult
    func apply(_ changes: [ChatChange], from transcript: ChatTranscript, renderer: ChatRenderer) -> Bool {
        guard let storage = textStorage, !changes.isEmpty else { return false }
        enum Slot { case kept(Int), fresh }
        var slots: [Slot] = entries.indices.map { .kept($0) }
        var updated = Set<Int>()
        var removed: [Int] = []
        for change in changes {
            switch change {
            case .inserted(let index) where index <= slots.count: slots.insert(.fresh, at: index)
            case .removed(let index) where index < slots.count:
                if case .kept(let entry) = slots.remove(at: index) { removed.append(entry) }
            case .updated(let index) where index < slots.count:
                if case .kept(let entry) = slots[index] { updated.insert(entry) }
            default:
                reload(transcript, renderer: renderer)
                return true
            }
        }
        let items = transcript.items
        guard slots.count == items.count else {
            reload(transcript, renderer: renderer)
            return true
        }

        storage.beginEditing()
        var starts: [Int] = []
        var offset = 0
        for entry in entries {
            starts.append(offset)
            offset += entry.length
        }
        for entry in removed.sorted(by: >) {
            storage.deleteCharacters(in: NSRange(location: starts[entry], length: entries[entry].length))
        }
        var next: [Entry] = []
        offset = 0
        for (slot, item) in zip(slots, items) {
            switch slot {
            case .fresh:
                let text = renderer.render(item)
                storage.insert(text, at: offset)
                next.append(Entry(id: item.id, length: text.length))
            case .kept(let entry):
                var length = entries[entry].length
                if updated.contains(entry) || entries[entry].id != item.id {
                    let text = renderer.render(item)
                    storage.replaceCharacters(in: NSRange(location: offset, length: length), with: text)
                    length = text.length
                }
                next.append(Entry(id: item.id, length: length))
            }
            offset += next[next.count - 1].length
        }
        storage.endEditing()
        entries = next
        return false
    }

    func range(ofItem id: Int) -> NSRange? {
        var offset = 0
        for entry in entries {
            if entry.id == id { return NSRange(location: offset, length: entry.length) }
            offset += entry.length
        }
        return nil
    }

    private func reload(_ transcript: ChatTranscript, renderer: ChatRenderer) {
        let text = NSMutableAttributedString()
        entries = transcript.items.map { item in
            let rendered = renderer.render(item)
            text.append(rendered)
            return Entry(id: item.id, length: rendered.length)
        }
        textStorage?.setAttributedString(text)
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, let parsed = ChatLink(url) { onLink?(parsed) }
    }
}
