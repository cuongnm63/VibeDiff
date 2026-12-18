import AppKit
import VibeDiffCore

nonisolated enum ChatLink: Equatable {
    case toggle(itemID: Int), tryAgain(itemID: Int), openFile(path: String), web(URL)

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
            case "retry":
                guard let id = Int(url.lastPathComponent) else { return nil }
                self = .tryAgain(itemID: id)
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
        case .tryAgain(let id): return URL(string: "\(scheme)://retry/\(id)")!
        case .openFile(let path):
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&+=#")
            return URL(string: "\(scheme)://open?path=" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))!
        case .web(let url): return url
        }
    }
}

extension NSAttributedString.Key {
    /// A `ChatDecoration` on every character of a paragraph that has one.
    nonisolated static let chatDecoration = NSAttributedString.Key("VibeDiffChatDecoration")
}

/// What a paragraph draws behind its text: a bubble or code background, quote bars, or a rule.
nonisolated final class ChatDecoration: NSObject, Sendable {
    enum Fill: Equatable { case bubble(width: CGFloat), code }

    let fill: Fill?
    let quoteDepth: Int
    let isRule: Bool
    /// Whether this paragraph starts or ends its block, so the background rounds that edge.
    let isFirst: Bool, isLast: Bool

    init(fill: Fill? = nil, quoteDepth: Int = 0, isRule: Bool = false, isFirst: Bool = true, isLast: Bool = true) {
        self.fill = fill
        self.quoteDepth = quoteDepth
        self.isRule = isRule
        self.isFirst = isFirst
        self.isLast = isLast
    }

    // By value, so two renders of the same text compare equal.
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ChatDecoration else { return false }
        return fill == other.fill && quoteDepth == other.quoteDepth && isRule == other.isRule && isFirst == other.isFirst && isLast == other.isLast
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(quoteDepth)
        hasher.combine(isRule)
        hasher.combine(isFirst)
        hasher.combine(isLast)
        return hasher.finalize()
    }
}

/// Draws a paragraph's decoration behind its text, inside the layout fragment so it is drawn only near the screen.
nonisolated final class ChatLayoutFragment: NSTextLayoutFragment {
    static let bubblePadding: CGFloat = 10
    /// The text container's `lineFragmentPadding`, left as AppKit sets it.
    static let linePadding: CGFloat = 5
    static let codePadding: CGFloat = 8
    private static let quoteStep: CGFloat = 14
    private static let radius: CGFloat = 8

    let decoration: ChatDecoration

    init(textElement: NSTextElement, range: NSTextRange?, decoration: ChatDecoration) {
        self.decoration = decoration
        super.init(textElement: textElement, range: range)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var containerWidth: CGFloat {
        textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
    }

    private var padding: CGFloat {
        textLayoutManager?.textContainer?.lineFragmentPadding ?? Self.linePadding
    }

    /// The text's lines, in the fragment's coordinates.
    private var linesBounds: CGRect {
        textLineFragments.reduce(CGRect.null) { $0.union($1.typographicBounds) }
    }

    /// The fragment's frame starts where its text starts; decorations are placed from the container's edge.
    private var left: CGFloat { -layoutFragmentFrame.minX }

    /// The bubble or code background, in the fragment's coordinates.
    var fillRect: CGRect? {
        guard let fill = decoration.fill, !linesBounds.isNull else { return nil }
        let lines = linesBounds
        let height = layoutFragmentFrame.height
        switch fill {
        case .bubble(let width):
            // The text starts at the fragment's origin; the width was measured at rendering, the pane may be narrower now.
            let pad = Self.bubblePadding
            let room = containerWidth - padding - pad - layoutFragmentFrame.minX
            let shown = width > 0 ? min(width, room) : lines.width
            let top = decoration.isFirst ? lines.minY - pad * 0.6 : 0
            let bottom = decoration.isLast ? lines.maxY + pad * 0.6 : height
            return CGRect(x: -pad, y: top, width: shown + 2 * pad, height: bottom - top)
        case .code:
            let pad = Self.codePadding
            let start = padding + CGFloat(decoration.quoteDepth) * Self.quoteStep
            let top = decoration.isFirst ? lines.minY - pad : 0
            let bottom = decoration.isLast ? lines.maxY + pad : height
            return CGRect(x: left + start, y: top, width: containerWidth - padding - start, height: bottom - top)
        }
    }

    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        if let fillRect { bounds = bounds.union(fillRect) }
        if decoration.quoteDepth > 0 || decoration.isRule {
            bounds = bounds.union(CGRect(x: left, y: 0, width: containerWidth, height: layoutFragmentFrame.height))
        }
        return bounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        if let fillRect, let fill = decoration.fill {
            let color = fill == .code ? ChatTheme.codeBackground : ChatTheme.bubble
            context.setFillColor(color.cgColor)
            context.addPath(Self.path(fillRect.offsetBy(dx: point.x, dy: point.y), radius: Self.radius,
                                      top: decoration.isFirst, bottom: decoration.isLast))
            context.fillPath()
        }
        if decoration.quoteDepth > 0 {
            context.setFillColor(ChatTheme.quoteBar.cgColor)
            let lines = linesBounds.isNull ? CGRect(x: 0, y: 0, width: 0, height: layoutFragmentFrame.height) : linesBounds
            for level in 0..<decoration.quoteDepth {
                let x = left + padding + CGFloat(level) * Self.quoteStep
                context.fill(CGRect(x: point.x + x, y: point.y + lines.minY, width: 3, height: lines.height))
            }
        }
        if decoration.isRule, !linesBounds.isNull {
            let start = padding + CGFloat(decoration.quoteDepth) * Self.quoteStep
            context.setFillColor(ChatTheme.quoteBar.cgColor)
            context.fill(CGRect(x: point.x + left + start, y: point.y + linesBounds.midY.rounded(), width: containerWidth - padding - start, height: 1))
        }
        context.restoreGState()
        super.draw(at: point, in: context)
    }

    /// A rectangle with rounded corners only on the edges the block starts or ends at; y grows downwards.
    private static func path(_ rect: CGRect, radius: CGFloat, top: Bool, bottom: Bool) -> CGPath {
        let r = min(radius, rect.height / 2, rect.width / 2)
        let path = CGMutablePath()
        let topRadius = top ? r : 0, bottomRadius = bottom ? r : 0
        path.move(to: CGPoint(x: rect.minX + topRadius, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: topRadius)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: bottomRadius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: bottomRadius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: topRadius)
        path.closeSubpath()
        return path
    }
}

/// The whole conversation in one TextKit 2 view; selectable, not editable. Each chat item owns one run of the text.
final class ChatTextView: NSTextView, NSTextLayoutManagerDelegate {
    var onLink: ((ChatLink) -> Void)?
    /// After the width settles: at once, or at the end of a live resize.
    var onWidthChange: (() -> Void)?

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
        // Selected code keeps its token colors.
        selectedTextAttributes.removeValue(forKey: .foregroundColor)
        textLayoutManager?.delegate = self
        setAccessibilityLabel("Conversation")
    }

    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           let decoration = paragraph.attributedString.attribute(.chatDecoration, at: 0, effectiveRange: nil) as? ChatDecoration {
            return ChatLayoutFragment(textElement: textElement, range: textElement.elementRange, decoration: decoration)
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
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
                let update = updated.contains(entry) && entries[entry].id == item.id ? renderer.update(item) : nil
                if case .unchanged? = update {
                } else if case .replace(let range, let text)? = update, NSMaxRange(range) <= length {
                    storage.replaceCharacters(in: NSRange(location: offset + range.location, length: range.length), with: text)
                    length += text.length - range.length
                } else if updated.contains(entry) || entries[entry].id != item.id {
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

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed, !inLiveResize { onWidthChange?() }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onWidthChange?()
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, let parsed = ChatLink(url) { onLink?(parsed) }
    }
}
