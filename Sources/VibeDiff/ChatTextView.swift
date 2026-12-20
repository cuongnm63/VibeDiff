import AppKit
import VibeDiffCore

nonisolated enum ChatLink: Equatable {
    case toggle(itemID: Int), toggleCall(id: String), tryAgain(itemID: Int), openFile(path: String), web(URL)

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
            case "call":
                guard let id = components?.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
                self = .toggleCall(id: id)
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
        case .toggleCall(let id): return URL(string: "\(scheme)://call?id=\(escaped(id))")!
        case .openFile(let path): return URL(string: "\(scheme)://open?path=\(escaped(path))")!
        case .web(let url): return url
        }
    }

    private static func escaped(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

extension NSAttributedString.Key {
    /// A `ChatDecoration` on every character of a paragraph that has one.
    nonisolated static let chatDecoration = NSAttributedString.Key("VibeDiffChatDecoration")
    /// A name within a sentence, in a small box. Its paragraph has a `ChatDecoration`.
    nonisolated static let chatInlineCode = NSAttributedString.Key("VibeDiffChatInlineCode")
}

/// What a paragraph draws behind its text: a bubble, the box of code, quote bars, a rule, or the line below a row of a table.
nonisolated final class ChatDecoration: NSObject, Sendable {
    enum Fill: Equatable { case bubble(width: CGFloat), code }

    let fill: Fill?
    let quoteDepth: Int
    let isRule: Bool
    /// Moves the box of code to the right.
    let inset: CGFloat
    /// Of the table whose row this is.
    let rowWidth: CGFloat?
    /// Whether this paragraph starts or ends its block, so the background rounds that edge.
    let isFirst: Bool, isLast: Bool

    init(fill: Fill? = nil, quoteDepth: Int = 0, isRule: Bool = false, inset: CGFloat = 0, rowWidth: CGFloat? = nil, isFirst: Bool = true, isLast: Bool = true) {
        self.fill = fill
        self.quoteDepth = quoteDepth
        self.isRule = isRule
        self.inset = inset
        self.rowWidth = rowWidth
        self.isFirst = isFirst
        self.isLast = isLast
    }

    // By value, so two renders of the same text compare equal.
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ChatDecoration else { return false }
        return fill == other.fill && quoteDepth == other.quoteDepth && isRule == other.isRule && inset == other.inset && rowWidth == other.rowWidth && isFirst == other.isFirst && isLast == other.isLast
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
    static let bubblePadding: CGFloat = 12
    /// The text container's `lineFragmentPadding`, left as AppKit sets it.
    static let linePadding: CGFloat = 5
    static let codePadding: CGFloat = 12
    static let quoteStep: CGFloat = 14
    /// Beside a name in a small box.
    static let codeMargin: CGFloat = 3.5
    private static let codeRadius: CGFloat = 8, bubbleRadius: CGFloat = 14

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
            let start = padding + CGFloat(decoration.quoteDepth) * Self.quoteStep + decoration.inset
            let top = decoration.isFirst ? lines.minY - pad : 0
            let bottom = decoration.isLast ? lines.maxY + pad : height
            return CGRect(x: left + start, y: top, width: containerWidth - padding - start, height: bottom - top)
        }
    }

    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        if let fillRect { bounds = bounds.union(fillRect) }
        if decoration.fill == nil {
            bounds = bounds.union(CGRect(x: left, y: -2, width: containerWidth, height: layoutFragmentFrame.height + 4))
        }
        return bounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        if let fillRect, let fill = decoration.fill {
            let rect = fillRect.offsetBy(dx: point.x, dy: point.y), top = decoration.isFirst, bottom = decoration.isLast
            func paint(_ rect: CGRect, _ color: NSColor, _ radius: CGFloat) {
                context.setFillColor(color.cgColor)
                context.addPath(Self.path(rect, radius: radius, top: top, bottom: bottom))
                context.fillPath()
            }
            if fill == .code {
                // The border is what the second fill leaves: each line draws only its own sides.
                paint(rect, ChatTheme.codeBorder, Self.codeRadius)
                paint(CGRect(x: rect.minX + 1, y: rect.minY + (top ? 1 : 0), width: rect.width - 2, height: rect.height - (top ? 1 : 0) - (bottom ? 1 : 0)), ChatTheme.codeBackground, Self.codeRadius - 1)
            } else {
                paint(rect, ChatTheme.bubble, Self.bubbleRadius)
            }
        }
        if let width = decoration.rowWidth, !decoration.isLast, !linesBounds.isNull {
            let start = padding + CGFloat(decoration.quoteDepth) * Self.quoteStep
            context.setFillColor((decoration.isFirst ? ChatTheme.quoteBar : ChatTheme.codeBorder).cgColor)
            context.fill(CGRect(x: point.x + left + start, y: (point.y + linesBounds.maxY + 5).rounded(), width: min(width, containerWidth - padding - start), height: 1))
        }
        drawInlineCode(at: point, in: context)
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

    private func drawInlineCode(at point: CGPoint, in context: CGContext) {
        guard decoration.fill == nil else { return }
        for line in textLineFragments {
            let text = line.attributedString, range = line.characterRange
            text.enumerateAttribute(.chatInlineCode, in: range) { value, found, _ in
                guard value != nil, found.length > 0 else { return }
                var end = NSMaxRange(found)
                // A blank at the end of a line takes no room.
                while end > found.location, [0x20, 0x2028].contains((text.string as NSString).character(at: end - 1)), end == NSMaxRange(range) { end -= 1 }
                guard end > found.location else { return }
                let from = line.locationForCharacter(at: found.location).x, to = line.locationForCharacter(at: end).x - (text.attribute(.kern, at: end - 1, effectiveRange: nil) as? CGFloat ?? 0)
                let font = text.attribute(.font, at: found.location, effectiveRange: nil) as? NSFont ?? ChatTheme.code()
                let baseline = line.typographicBounds.minY + line.glyphOrigin.y
                let box = CGRect(x: point.x + line.typographicBounds.minX + from - 3, y: point.y + baseline - font.ascender - 0.5, width: to - from + 6, height: font.ascender - font.descender + 1.5)
                guard to > from else { return }
                for (rect, color, radius) in [(box, ChatTheme.inlineCodeBorder, 4.5), (box.insetBy(dx: 0.75, dy: 0.75), ChatTheme.inlineCodeBackground, 3.75)] as [(CGRect, NSColor, CGFloat)] {
                    context.setFillColor(color.cgColor)
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil))
                    context.fillPath()
                }
            }
        }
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

    /// `isRendered` false: the item takes no text yet; it is rendered in a later frame.
    private struct Entry { let id: Int; var length: Int; var isRendered = true }
    private var entries: [Entry] = []

    /// Rendered text of waiting items, by item id, until all of them can be put in at once.
    private var prepared: [Int: NSAttributedString] = [:]
    /// Waiting items being rendered in the background, by item id, with their markdown.
    private var preparing: [Int: String] = [:]

    /// Some items still wait to be rendered.
    var hasWaitingItems: Bool { entries.contains { !$0.isRendered } }

    /// The part of the text the scroll view shows; unlike `visibleRect`, also while the chat is hidden.
    private var shownRect: NSRect { enclosingScrollView?.contentView.documentVisibleRect ?? visibleRect }

    /// The reader is at the end, within a few points.
    var isScrolledToEnd: Bool { shownRect.maxY >= frame.height - 24 }

    /// Whether the reader was at the end when the chat was hidden or a live resize began; nil otherwise.
    private var heldAtEnd: Bool?
    private var scrolledWhileHeld = false
    /// Where a reader who was not at the end was then, from the start: new messages come below.
    private var heldLine: (fromStart: Int, below: CGFloat)?

    /// From the last line to the lower edge of what is shown; nil while that line is not laid out.
    var distanceOfTextToEnd: CGFloat? {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let viewport = layout.textViewportLayoutController.viewportRange,
              content.offset(from: viewport.endLocation, to: content.documentRange.endLocation) <= 2,
              let last = content.location(content.documentRange.endLocation, offsetBy: -1), let fragment = layout.textLayoutFragment(for: last) else { return nil }
        return shownRect.maxY - fragment.layoutFragmentFrame.maxY - textContainerOrigin.y
    }

    /// New text should keep the reader at the end.
    var followsEnd: Bool { heldAtEnd ?? isScrolledToEnd }
    /// Earlier messages are being put in above a reader at the end. Heights are estimates until then, so being off the end says nothing.
    private var isFilling = false
    private var isFollowing = false

    /// After text was put in for a reader at the end.
    func followEnd() {
        if hasWaitingItems {
            if heldAtEnd == nil { (heldAtEnd, isFilling) = (true, true) }
            scrollToEndOfDocument(nil)
        } else if isFilling {
            isFilling = false
            releasePlace()
        } else {
            scrollToEndOfDocument(nil)
        }
    }

    /// The text always ends with this, after the items: text ending in a line break gives its last paragraph an extra
    /// line, so each item put in below would lay out and draw the one above it again.
    static let endMark = "\u{200B}\n"
    private static var endMarkText: NSAttributedString {
        NSAttributedString(string: endMark, attributes: [.font: ChatTheme.body, .foregroundColor: ChatTheme.text])
    }

    /// The conversation's text, without the end mark.
    var conversation: NSAttributedString {
        guard let storage = textStorage else { return NSAttributedString() }
        return storage.attributedSubstring(from: NSRange(location: 0, length: max(0, storage.length - (Self.endMark as NSString).length)))
    }

    /// Selected ranges drawn by the chat itself, over the opaque backgrounds that cover the selection layer.
    private var drawnSelection: [NSRange] = []
    private var drawnSelectionColor: NSColor?
    /// While the text is edited the selection is moved in steps; it is drawn once the edit is done.
    private var isPuttingInText = false

    /// TextKit 2 keeps the layout of text it has shown, about 150 bytes a character. Once the visible area has covered
    /// this many characters, the layout further than `laidOutMargin` from it is dropped.
    static let laidOutLimit = 60_000
    static let laidOutMargin = 15_000
    /// Characters the visible area has covered since layout was last dropped.
    private var covered: Range<Int>?
    private var releaseScheduled = false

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
        // Text replacement checks every edit on another thread; over a long conversation it kept a core busy.
        enabledTextCheckingTypes = 0
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        textLayoutManager?.delegate = self
        textStorage?.setAttributedString(Self.endMarkText)
        setAccessibilityLabel("Conversation")
    }

    /// One text instead of a conversation.
    func showPage(_ text: NSAttributedString) {
        let whole = NSMutableAttributedString(attributedString: text)
        whole.append(Self.endMarkText)
        isPuttingInText = true
        textStorage?.setAttributedString(whole)
        isPuttingInText = false
        drawSelection()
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
    /// With a deadline, new items are rendered from the last one up while time is left, then waiting items: one frame
    /// renders at most one item past the deadline. Returns true when the batch did not fit and every item was rendered again.
    @discardableResult
    func apply(_ changes: [ChatChange], from transcript: ChatTranscript, renderer: ChatRenderer,
               until deadline: ContinuousClock.Instant? = nil) -> Bool {
        var rendered = 0
        hideCopyButton()
        isPuttingInText = true
        let reloaded = applyChanges(changes, from: transcript, renderer: renderer, until: deadline, rendered: &rendered)
        if let deadline, hasWaitingItems {
            renderWaiting(from: transcript, renderer: renderer, until: deadline, rendered: rendered)
        }
        isPuttingInText = false
        drawSelection()
        return reloaded
    }

    private func applyChanges(_ changes: [ChatChange], from transcript: ChatTranscript, renderer: ChatRenderer,
                              until deadline: ContinuousClock.Instant?, rendered: inout Int) -> Bool {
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
                reload(transcript, renderer: renderer, until: deadline, rendered: &rendered)
                return true
            }
        }
        let items = transcript.items
        guard slots.count == items.count else {
            reload(transcript, renderer: renderer, until: deadline, rendered: &rendered)
            return true
        }
        // The newest items first: they are the ones on screen.
        var freshTexts: [Int: NSAttributedString] = [:]
        for position in slots.indices.reversed() {
            guard case .fresh = slots[position] else { continue }
            if let deadline, rendered > 0, ContinuousClock.now >= deadline { break }
            if deadline != nil, renderer.slowMarkdown(items[position]) != nil { continue }
            freshTexts[position] = renderer.render(items[position])
            rendered += 1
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
        for (position, (slot, item)) in zip(slots, items).enumerated() {
            switch slot {
            case .fresh:
                guard let text = freshTexts[position] else {
                    next.append(Entry(id: item.id, length: 0, isRendered: false))
                    break
                }
                storage.insert(text, at: offset)
                next.append(Entry(id: item.id, length: text.length))
            case .kept(let entry) where !entries[entry].isRendered:
                if updated.contains(entry) || entries[entry].id != item.id {
                    prepared[entries[entry].id] = nil
                    preparing[entries[entry].id] = nil
                }
                next.append(Entry(id: item.id, length: 0, isRendered: false))
            case .kept(let entry):
                var length = entries[entry].length
                let update = updated.contains(entry) && entries[entry].id == item.id ? renderer.update(item) : nil
                if case .unchanged? = update {
                } else if case .replace(let range, let text)? = update, NSMaxRange(range) <= length {
                    replaceChangedParagraphs(NSRange(location: offset + range.location, length: range.length), with: text, in: storage)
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

    /// The first line on screen, as characters from the end of the text, which text put in above it does not change, and
    /// how far the top of the visible area is below that line's top.
    private func lineAtTop() -> (fromEnd: Int, below: CGFloat)? {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let storage = textStorage else { return nil }
        let top = shownRect.minY - textContainerOrigin.y
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(top, 0))) else { return nil }
        let line = fragment.textLineFragments.last { fragment.layoutFragmentFrame.minY + $0.typographicBounds.minY <= top }
            ?? fragment.textLineFragments.first
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            + (line?.characterRange.location ?? 0)
        let lineTop = fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0)
        return (storage.length - start, top - lineTop)
    }

    /// For a reader who is not at the end, while items above are rendered again for another width.
    func keepingPlace(_ change: () -> Void) {
        guard !followsEnd, let line = lineAtTop(), let storage = textStorage else { return change() }
        var left = storage.length - line.fromEnd
        let item = entries.first { entry in
            if left < entry.length { return true }
            left -= entry.length
            return false
        }
        change()
        guard let item, let range = range(ofItem: item.id) else { return }
        scroll(toLine: (storage.length - range.location - min(left, range.length), line.below), fromTheEnd: false)
    }

    /// Puts that line back where it was. TextKit only estimates the height of text it has not laid out, and the estimate
    /// changes as it lays out around the new place, so the viewport is moved to the line until the line reads back.
    /// `fromTheEnd`: after text was put in above, which the view grows to only from the end.
    private func scroll(toLine anchor: (fromEnd: Int, below: CGFloat), fromTheEnd: Bool = true) {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let storage = textStorage,
              anchor.fromEnd <= storage.length,
              let location = content.location(content.documentRange.location, offsetBy: storage.length - anchor.fromEnd)
        else { return }
        let viewport = layout.textViewportLayoutController
        if fromTheEnd {
            // The end first, which TextKit places without laying out the text above it; the view grows to the new text.
            scrollToEndOfDocument(nil)
            viewport.layoutViewport()
        }
        for _ in 0..<4 {
            let lineTop = viewport.relocateViewport(to: location)
            scroll(NSPoint(x: shownRect.minX, y: lineTop + anchor.below + textContainerOrigin.y))
            viewport.layoutViewport()
            if let now = lineAtTop(), now.fromEnd == anchor.fromEnd { return }
        }
    }

    /// Leaves the paragraphs at the start that did not change, so TextKit keeps their layout: an open code block is
    /// rendered again on every frame while it streams.
    private func replaceChangedParagraphs(_ range: NSRange, with text: NSAttributedString, in storage: NSTextStorage) {
        let old = storage.mutableString, new = text.string as NSString
        var kept = 0
        while kept < new.length, kept < range.length {
            let oldParagraph = old.paragraphRange(for: NSRange(location: range.location + kept, length: 0))
            let newParagraph = new.paragraphRange(for: NSRange(location: kept, length: 0))
            guard oldParagraph.location == range.location + kept, oldParagraph.length == newParagraph.length,
                  NSMaxRange(oldParagraph) <= NSMaxRange(range),
                  storage.attributedSubstring(from: oldParagraph).isEqual(to: text.attributedSubstring(from: newParagraph)) else { break }
            kept += newParagraph.length
        }
        storage.replaceCharacters(in: NSRange(location: range.location + kept, length: range.length - kept),
                                  with: text.attributedSubstring(from: NSRange(location: kept, length: text.length - kept)))
    }

    override func layout() {
        super.layout()
        noteVisibleText()
    }

    private func noteVisibleText() {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        let union = covered.map { min($0.lowerBound, start)..<max($0.upperBound, end) } ?? start..<end
        covered = union
        guard union.count > Self.laidOutLimit, !releaseScheduled else { return }
        releaseScheduled = true
        // Not while TextKit lays out.
        DispatchQueue.main.async { [weak self] in self?.releaseDistantLayout() }
    }

    /// Drops the layout of text far from the visible area; the reader's line stays where it is.
    func releaseDistantLayout() {
        releaseScheduled = false
        guard let layout = textLayoutManager, let content = layout.textContentManager, let storage = textStorage,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let documentStart = content.documentRange.location
        let start = content.offset(from: documentStart, to: viewport.location)
        let end = content.offset(from: documentStart, to: viewport.endLocation)
        let keep = max(0, start - Self.laidOutMargin)..<min(storage.length, end + Self.laidOutMargin)
        let atEnd = followsEnd
        let anchor = atEnd ? nil : lineAtTop()
        for range in [keep.upperBound..<storage.length, 0..<keep.lowerBound] where !range.isEmpty {
            guard let from = content.location(documentStart, offsetBy: range.lowerBound),
                  let to = content.location(documentStart, offsetBy: range.upperBound),
                  let textRange = NSTextRange(location: from, end: to) else { continue }
            layout.invalidateLayout(for: textRange)
        }
        if atEnd {
            scrollToEndOfDocument(nil)
        } else if let anchor {
            scroll(toLine: anchor, fromTheEnd: false)
        }
        covered = keep
    }

    func range(ofItem id: Int) -> NSRange? {
        var offset = 0
        for entry in entries {
            if entry.id == id { return NSRange(location: offset, length: entry.length) }
            offset += entry.length
        }
        return nil
    }

    private func reload(_ transcript: ChatTranscript, renderer: ChatRenderer, until deadline: ContinuousClock.Instant?,
                        rendered: inout Int) {
        entries = []
        prepared = [:]
        preparing = [:]
        textStorage?.setAttributedString(Self.endMarkText)
        _ = applyChanges(transcript.items.indices.map { .inserted($0) }, from: transcript, renderer: renderer, until: deadline,
                         rendered: &rendered)
    }

    /// Renders waiting items from the last one up while time is left; at least one when the frame has rendered nothing
    /// yet. A frame that renders nothing puts them all in with one edit: every edit above the shown text costs time in
    /// proportion to the whole text. The transcript must be the one the last `apply` saw.
    private func renderWaiting(from transcript: ChatTranscript, renderer: ChatRenderer, until deadline: ContinuousClock.Instant,
                               rendered: Int) {
        guard let storage = textStorage, entries.count == transcript.items.count else { return }
        var rendered = rendered
        for index in entries.indices.reversed() {
            let id = entries[index].id
            guard !entries[index].isRendered, prepared[id] == nil, preparing[id] == nil else { continue }
            if let markdown = renderer.slowMarkdown(transcript.items[index]) {
                prepare(id, markdown, width: renderer.textWidth)
                continue
            }
            if rendered > 0, ContinuousClock.now >= deadline { break }
            prepared[id] = renderer.render(transcript.items[index])
            rendered += 1
        }
        guard rendered == 0, preparing.isEmpty else { return }
        var runs: [(at: Int, text: NSMutableAttributedString)] = []
        var offset = 0
        var previousWaited = false
        for index in entries.indices {
            let entry = entries[index]
            if !entry.isRendered, let text = prepared[entry.id] {
                if !previousWaited { runs.append((offset, NSMutableAttributedString())) }
                runs[runs.count - 1].text.append(text)
                entries[index] = Entry(id: entry.id, length: text.length)
                previousWaited = true
            } else {
                previousWaited = false
            }
            offset += entry.length
        }
        prepared = [:]
        // A reader who scrolled up keeps their place; one at the end stays there.
        let anchor = followsEnd ? nil : lineAtTop()
        storage.beginEditing()
        // From the end, so putting a run in does not move the ones before it.
        for run in runs.reversed() { storage.insert(run.text, at: run.at) }
        storage.endEditing()
        if let anchor { scroll(toLine: anchor) }
    }

    /// Renders the markdown off the main thread, as `ChatRenderer.render` would; dropped if the item changed meanwhile.
    private func prepare(_ id: Int, _ markdown: String, width: CGFloat) {
        preparing[id] = markdown
        Task.detached(priority: .userInitiated) { [weak self] in
            let text = ChatMarkdownText(ChatMarkdown.render(markdown, streaming: false, width: width))
            await MainActor.run {
                guard let self, self.preparing[id] == markdown else { return }
                self.preparing[id] = nil
                self.prepared[id] = text.value
            }
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let end = max(0, (textStorage?.length ?? 0) - (Self.endMark as NSString).length)
        let kept = ranges.map { value -> NSValue in
            let range = value.rangeValue
            let start = min(range.location, end)
            return NSValue(range: NSRange(location: start, length: min(NSMaxRange(range), end) - start))
        }
        super.setSelectedRanges(kept, affinity: affinity, stillSelecting: stillSelecting)
        if !isPuttingInText { drawSelection() }
    }

    override func becomeFirstResponder() -> Bool {
        defer { drawSelection() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { drawSelection() }
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: window)
            if let newWindow { center.addObserver(self, selector: #selector(keyChanged), name: name, object: newWindow) }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func keyChanged(_ notification: Notification) { drawSelection() }

    /// The selection as a background of the text, which TextKit draws above the bubbles and code backgrounds.
    /// Cleared over the whole text: an edit moves rendering attributes with the text.
    private func drawSelection() {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let storage = textStorage else { return }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
        let active = window?.isKeyWindow == true && window?.firstResponder === self
        let color = active ? (selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor)
            : .unemphasizedSelectedTextBackgroundColor
        guard ranges != drawnSelection || color != drawnSelectionColor else { return }
        func textRange(_ range: NSRange) -> NSTextRange? {
            guard NSMaxRange(range) <= storage.length,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length) else { return nil }
            return NSTextRange(location: start, end: end)
        }
        layout.removeRenderingAttribute(.backgroundColor, for: content.documentRange)
        for range in ranges { if let range = textRange(range) { layout.addRenderingAttribute(.backgroundColor, value: color, for: range) } }
        drawnSelection = ranges
        drawnSelectionColor = color
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        // Laying out text that comes into view corrects its height, which would leave the end behind.
        let follows = !isFollowing && newSize.height != frame.height && window != nil && followsEnd
        super.setFrameSize(newSize)
        if follows, !isScrolledToEnd {
            isFollowing = true
            scrollToEndOfDocument(nil)
            isFollowing = false
        }
        if changed, !inLiveResize { onWidthChange?() }
    }

    // Collapsing or opening the pane with an animation is a live resize too.
    override func viewWillStartLiveResize() {
        holdPlace()
        super.viewWillStartLiveResize()
    }

    override func viewDidEndLiveResize() {
        let anchor = scrolledWhileHeld && heldAtEnd == false ? lineAtTop() : nil
        // Scrolls back to the text that was at the top before the resize.
        super.viewDidEndLiveResize()
        if let anchor { scroll(toLine: anchor, fromTheEnd: false) }
        if !isHiddenOrHasHiddenAncestor { releasePlace() }
        onWidthChange?()
    }

    override func viewDidHide() {
        super.viewDidHide()
        holdPlace()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if heldAtEnd == true { scrollToEndOfDocument(nil) }
        // Again once the views around it have their size.
        DispatchQueue.main.async { [weak self] in
            guard let self, !isHiddenOrHasHiddenAncestor, !inLiveResize else { return }
            window?.layoutIfNeeded()
            releasePlace()
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSScrollView.didLiveScrollNotification, object: nil)
        if let scroll = enclosingScrollView {
            center.addObserver(self, selector: #selector(scrolledByHand), name: NSScrollView.didLiveScrollNotification, object: scroll)
        }
    }

    /// A person who scrolls during a resize decides their place anew.
    @objc private func scrolledByHand(_ notification: Notification) {
        guard heldAtEnd != nil else { return }
        heldAtEnd = isScrolledToEnd
        scrolledWhileHeld = true
    }

    /// TextKit guesses the height of text it has not laid out, so the end of the view can be far past that of the text.
    private func showEnd() {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let last = content.location(content.documentRange.endLocation, offsetBy: -1) else { return scrollToEndOfDocument(nil) }
        let viewport = layout.textViewportLayoutController
        isFollowing = true
        defer { isFollowing = false }
        for _ in 0..<6 {
            scrollToEndOfDocument(nil)
            viewport.layoutViewport()
            // All of it is in view.
            if frame.height <= shownRect.height + 1 { return }
            if let distance = distanceOfTextToEnd, distance > -1, distance < 60 { return fitHeight() }
            let top = viewport.relocateViewport(to: last)
            guard top < 10 * frame.height else { break }
            scroll(NSPoint(x: shownRect.minX, y: max(0, top + textContainerOrigin.y + 40 - shownRect.height)))
            viewport.layoutViewport()
        }
        fitHeight()
        scrollToEndOfDocument(nil)
    }

    /// Once the last line is laid out its place is no guess any more.
    private func fitHeight() {
        guard let distance = distanceOfTextToEnd, distance > -1 else { return }
        let height = shownRect.maxY - distance + textContainerInset.height
        if abs(height - frame.height) > 1 { setFrameSize(NSSize(width: frame.width, height: max(height, shownRect.height))) }
        scrollToEndOfDocument(nil)
    }

    private func holdPlace() {
        guard heldAtEnd == nil else { return }
        heldAtEnd = isScrolledToEnd
        heldLine = heldAtEnd == false ? lineAtTop().map { ((textStorage?.length ?? 0) - $0.fromEnd, $0.below) } : nil
    }

    private func releasePlace() {
        if heldAtEnd == true {
            showEnd()
        } else if heldAtEnd == false, !scrolledWhileHeld, let heldLine {
            scroll(toLine: ((textStorage?.length ?? 0) - heldLine.fromStart, heldLine.below), fromTheEnd: false)
        }
        heldLine = nil
        heldAtEnd = nil
        scrolledWhileHeld = false
    }

    // MARK: Copying code

    /// At the corner of the code below the pointer.
    private(set) var copyButton: QuietButton?
    private var copiedRange = NSRange()

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if copyButton.map({ $0.frame.contains(convert(event.locationInWindow, from: nil)) }) != true { hideCopyButton() }
    }

    func pointerMoved(to point: NSPoint) {
        if let copyButton, copyButton.frame.contains(point) { return }
        let place = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard let layout = textLayoutManager, let content = layout.textContentManager, let storage = textStorage,
              let fragment = layout.textLayoutFragment(for: place) as? ChatLayoutFragment, fragment.decoration.fill == .code, let area = fragment.fillRect,
              area.offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY).contains(place) else { return hideCopyButton() }
        let range = codeRange(around: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location), in: storage)
        guard copyButton == nil || copiedRange != range, let start = content.location(content.documentRange.location, offsetBy: range.location),
              let first = layout.textLayoutFragment(for: start) as? ChatLayoutFragment, let top = first.fillRect else { return }
        hideCopyButton()
        let button = IconButton("doc.on.doc", "Copy", size: 24, pointSize: 11)
        button.target = self
        button.action = #selector(copyCode(_:))
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        effectiveAppearance.performAsCurrentDrawingAppearance { button.layer?.backgroundColor = ChatTheme.codeBackground.cgColor }
        let corner = first.layoutFragmentFrame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        button.frame = NSRect(x: corner.minX + top.maxX - 29, y: max(corner.minY + top.minY + 5, shownRect.minY + 5), width: 24, height: 24)
        addSubview(button)
        (copyButton, copiedRange) = (button, range)
    }

    /// All lines of one box.
    private func codeRange(around location: Int, in storage: NSTextStorage) -> NSRange {
        let string = storage.mutableString
        func decoration(_ location: Int) -> ChatDecoration? { storage.attribute(.chatDecoration, at: location, effectiveRange: nil) as? ChatDecoration }
        var start = string.paragraphRange(for: NSRange(location: location, length: 0)), end = start
        while start.location > 0, decoration(start.location)?.isFirst == false { start = string.paragraphRange(for: NSRange(location: start.location - 1, length: 0)) }
        while NSMaxRange(end) < string.length, decoration(end.location)?.isLast == false { end = string.paragraphRange(for: NSRange(location: NSMaxRange(end), length: 0)) }
        return NSUnionRange(start, end)
    }

    private func hideCopyButton() {
        copyButton?.removeFromSuperview()
        copyButton = nil
    }

    @objc private func copyCode(_ sender: Any?) {
        guard let copyButton, let storage = textStorage, NSMaxRange(copiedRange) <= storage.length else { return }
        let text = storage.mutableString.substring(with: copiedRange)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text.hasSuffix("\n") ? String(text.dropLast()) : text, forType: .string)
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        copyButton.toolTip = "Copied"
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, let parsed = ChatLink(url) { onLink?(parsed) }
    }
}
