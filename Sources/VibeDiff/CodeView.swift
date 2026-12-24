import AppKit
import CoreText
import VibeDiffCore

/// A color for part of a line; the range is in UTF-16 units of the line as it is in the file.
struct ColoredRange: Equatable {
    let range: Range<Int>
    let color: NSColor
}

typealias ColorSource = (_ side: LineSide, _ lines: Range<Int>) -> [[ColoredRange]]

/// Draws the diff of one file in one of the three modes. It lives in a scroll view; only rows in the area being drawn get a `CTLine`.
final class CodeView: NSView {
    static let tabWidth = 4
    static let maxLineLength = 2000
    private static let cacheLimit = 1000
    private static let rightPadding: CGFloat = 24

    /// Syntax colors, asked for once per range of nearby lines of one side. The result has one array per line of
    /// the range; the ranges are applied by the one place that builds a line.
    var colorSource: ColorSource? {
        didSet { invalidateColors() }
    }
    var onToggleFold: ((Int) -> Void)?
    /// Without it, a selection offers nothing.
    var onSendSelection: (() -> Void)?
    let sendButton = SelectionButton()
    /// Blocks that can be collapsed, by the line above what they hide.
    var blocks: [Int: CodeBlock] = [:] { didSet { if blocks != oldValue { redraw() } } }
    var onToggleBlock: ((_ header: Int) -> Void)?
    /// How often the functions of the new version are used, by their line.
    var usageHints: [Int: String] = [:] { didSet { if usageHints != oldValue { placeGaps() } } }
    var onShowUsages: ((_ line: Int, _ area: NSRect) -> Void)?
    /// The caret came to a line.
    var onClickLine: ((LineKey) -> Void)?
    /// See CodeView+Hints: the rows with a gap above them, in order, and who wrote the line with the caret.
    var gapRows: [Int] = []
    /// How high the gaps are together before each of them, and at the end all.
    var gapSums: [CGFloat] = [0]
    /// The rows with usages above them.
    var hints: [Int] = []
    /// By row, how much of the gap above it is for open changes.
    var rooms: [Int: CGFloat] = [:]
    /// Leaves room below the changes of a whole file to show what was there.
    var opensChanges = false { didSet { if opensChanges != oldValue { placeGaps() } } }
    /// By the diff's hunks, those closed by hand.
    var hiddenChanges: Set<Int> = []
    var clickedLine: ClickedLine?
    var lineNote: LineNote? { didSet { if lineNote != oldValue { redraw() } } }
    var noteToolTip: (tag: NSView.ToolTipTag, text: NSString, area: CGRect)?
    var onShowCommit: ((String) -> Void)?
    var onMenu: (() -> NSMenu?)?
    /// Holds the place that a list of usages opens below.
    let usageAnchor = NSView()
    var changeBarColor = Theme.changeBar
    /// See CodeView+Comments. nil: the lines of this file cannot be commented on.
    var comments: LineComments? {
        didSet {
            guard comments != oldValue else { return }
            if (comments == nil) != (oldValue == nil) {
                computeGutter()
                updateFrame()
            }
            redraw()
        }
    }
    var commentedRow: CommentedRow? { didSet { if commentedRow != oldValue { redraw() } } }
    /// Command-Delete, where nothing can be typed.
    var onDelete: (() -> Void)?
    /// See CodeView+Edit. Without it, nothing can be typed. Ranges are UTF-8 offsets: what was selected, and what is to be.
    var onEdit: ((_ edit: TextEdit, _ before: Range<Int>, _ after: Range<Int>) -> Void)?
    var onUndo: ((_ back: Bool) -> Void)?
    var canUndo: (_ back: Bool) -> Bool = { _ in false }
    /// How a comment looks in a line of the new version.
    var commentMarks: (_ line: Int) -> CommentMarks? = { _ in nil }
    /// The state of the pasteboard after a whole line was cut into it.
    var cutLine: Int?
    /// What an input method may still change.
    var markedText: Range<Int>? { didSet { if markedText != oldValue { redraw() } } }
    var onComment: ((_ key: LineKey, _ area: NSRect) -> Void)?
    /// See CodeView+Links. Lines are those of the new version.
    var linkSource: ((_ line: Int, _ utf16Offset: Int) -> CodeLink?)?
    var onOpenLink: ((_ link: CodeLink, _ area: NSRect) -> Void)?
    var hoveredLink: ShownLink? { didSet { if hoveredLink != oldValue { redraw() } } }

    /// The rows of the change the keyboard reached last; drawn as a bar at the left edge of the gutter. Empty for a deletion.
    var markedChange: Range<Int>? {
        didSet { if markedChange != oldValue { redraw() } }
    }

    /// The matches of the find bar and the line opened from a search; see CodeView+Find.
    var highlights = FindHighlights() {
        didSet { redraw() }
    }
    /// A yellow band on it; otherwise only the caret shows where it is.
    var drawsMarkedLine = false
    var markedLine: LineKey? {
        didSet { if markedLine != oldValue { redraw() } }
    }

    private let font = Theme.codeFont()
    // Without this, CTLineDraw ignores the context's fill color and draws black.
    private static let fromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
    private static let foreground = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    lazy var textAttributes: [NSAttributedString.Key: Any] = [.font: font, Self.fromContext: true]
    let lineHeight = Theme.lineHeight
    let charWidth: CGFloat
    let ascent: CGFloat
    let descent: CGFloat

    private(set) var diff: FileDiff?
    var rows: [DiffRow] { layout.rows }
    /// The rows with and without those of collapsed blocks.
    private(set) var layout = CollapsedRows([], of: FileDiff(old: TextLines(""), new: TextLines(""), hunks: []), hiding: [])
    private(set) var mode: DiffMode = .unified
    /// Boundaries above rows, in full mode only, which are stops of their own.
    private(set) var deletions: [Int] = []
    /// See CodeView+Changes.
    private(set) var changeMarks: [ChangeMark] = []
    var onOpenChange: ((Int) -> Void)?
    var hoveredChange: Int? { didSet { if hoveredChange != oldValue { redraw() } } }
    /// The half of split mode that the selection is in.
    var selectionSide: LineSide = .new
    var anchor: TextPosition?
    /// The caret stands here.
    var head: TextPosition? { didSet { if head != oldValue { redraw() } } }
    let caret = CaretView(frame: .zero)
    /// Where the caret wants to be in lines that are long enough, while it moves up and down.
    var goalX: CGFloat?
    private(set) var numberDigits = 1
    private(set) var gutterWidth: CGFloat = 0
    static let textInset: CGFloat = 8
    var textOrigin: CGFloat { gutterWidth + Self.textInset }
    private var textWidth: CGFloat = 0
    private var frameUpdateScheduled = false

    struct LineKey: Hashable {
        let side: LineSide
        let line: Int
    }
    private var lineCache: [LineKey: DisplayLine] = [:]
    private var pendingColors: [LineKey: [ColoredRange]] = [:]
    var markCache: [LineKey: Range<Int>?] = [:]
    private var numberCache: [Int: CTLine] = [:]
    private var resolvedColors: [ObjectIdentifier: (color: NSColor, cgColor: CGColor)] = [:]
    private var coloredAttributes: [ObjectIdentifier: CFDictionary] = [:]
    lazy var plusLine = CTLineCreateWithAttributedString(NSAttributedString(string: "+", attributes: textAttributes))
    lazy var minusLine = CTLineCreateWithAttributedString(NSAttributedString(string: "-", attributes: textAttributes))
    var autoscrollTimer: Timer?
    var dragWindowPoint: NSPoint?
    var isTrackingDrag = false
    var lastFoldClick: TimeInterval?

    override init(frame: NSRect) {
        let ctFont = Theme.codeFont() as CTFont
        charWidth = CTFontGetAdvancesForGlyphs(ctFont, .horizontal, [CTFontGetGlyphWithName(ctFont, "M" as CFString)], nil, 1)
        ascent = CTFontGetAscent(ctFont)
        descent = CTFontGetDescent(ctFont)
        super.init(frame: frame)
        usageAnchor.isHidden = true
        addSubview(usageAnchor)
        caret.displayMode = .hidden
        caret.color = Theme.text
        addSubview(caret)
        computeGutter()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The pointer is over the code, which sets its cursor with every move: a cursor rectangle would also count below a panel.
    var isPointerInside = false
    /// The text moved, or what is around it changed.
    var onScroll: () -> Void = {}
    /// What has a name and more than one line, outer ones first.
    var scopes: [CodeDefinition] = [] { didSet { if scopes != oldValue { onScroll() } } }
    /// True to grow the selection, false to take back the last step.
    var onExtendSelection: ((Bool) -> Void)?

    // MARK: Content

    func show(_ diff: FileDiff, rows: [DiffRow], mode: DiffMode = .unified, hiding lines: [Range<Int>] = []) {
        let sameText = self.mode == mode && self.diff.map { $0.old == diff.old && $0.new == diff.new } ?? false
        let previousRows = self.rows
        let layout = CollapsedRows(rows, of: diff, hiding: lines)
        let rows = layout.rows
        func moved(_ position: TextPosition?) -> TextPosition? {
            guard sameText, let position, previousRows.indices.contains(position.row) else { return nil }
            let row = previousRows[position.row], line = row.line(in: selectionColumn.side)
            // A line can be a changed one by now.
            guard let index = rows.firstIndex(of: row) ?? line.flatMap({ line in rows.firstIndex { $0.line(in: selectionColumn.side).map { $0 == line } == true } }) else { return nil }
            return TextPosition(row: index, utf16Offset: position.utf16Offset)
        }
        let caretLine = caretLine, previous = self.diff
        let newAnchor = moved(anchor)
        let newHead = moved(head)
        self.diff = diff
        self.layout = layout
        self.mode = mode
        // In full mode a line has the number of its row in `layout.all`.
        deletions = allDeletions.filter { layout.lines(hiding: $0) == nil }.map(layout.row)
        changeMarks = Self.marksChanges(mode, diff) ? Self.changeMarks(of: diff, in: layout) : []
        (anchor, head) = newAnchor != nil && newHead != nil ? (newAnchor, newHead) : (nil, nil)
        let offersSelection = !sendButton.isHidden
        hideSendButton()
        hoveredLink = nil
        hoveredChange = nil
        markedChange = nil
        if !sameText { (clickedLine, lineNote) = (nil, nil) }
        if head == nil, let (key, offset) = caretLine, let previous {
            let line = key.side == .old ? previous.old.relocate(line: key.line, in: diff.old) : previous.new.relocate(line: key.line, in: diff.new)
            putCaret(on: LineKey(side: key.side, line: line), utf16Offset: offset)
        }
        makeGaps()
        lineCache.removeAll()
        markCache.removeAll()
        numberCache.removeAll()
        computeGutter()
        textWidth = CGFloat(estimatedColumns()) * charWidth
        updateFrame()
        if offersSelection { placeSendButton() }
        setNeedsDisplay(bounds)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// `deletions` with every block open.
    var allDeletions: [Int] { mode == .full ? diff?.deletions ?? [] : [] }

    /// Call when the colors the source would return changed.
    func invalidateColors() {
        lineCache.removeAll()
        redraw()
    }

    func clear() {
        stopAutoscroll()
        hideSendButton()
        hoveredLink = nil
        commentedRow = nil
        dropMarkedText()
        diff = nil
        layout = CollapsedRows([], of: FileDiff(old: TextLines(""), new: TextLines(""), hunks: []), hiding: [])
        blocks = [:]
        (clickedLine, lineNote, goalX) = (nil, nil, nil)
        usageHints = [:]
        scopes = []
        deletions = []
        changeMarks = []
        makeGaps()
        hoveredChange = nil
        anchor = nil
        head = nil
        markedChange = nil
        markedLine = nil
        highlights = FindHighlights()
        lineCache.removeAll()
        markCache.removeAll()
        numberCache.removeAll()
        updateFrame()
        setNeedsDisplay(bounds)
    }

    private func computeGutter() {
        let largest = max(diff?.old.count ?? 0, diff?.new.count ?? 0, 1)
        numberDigits = String(largest).count
        let numbers = CGFloat(numberDigits) * charWidth
        gutterWidth = commentSpace + ceil(10 + numbers + 12 + (mode == .unified ? numbers + 12 : 0) + charWidth + 12)
    }

    private func estimatedColumns() -> Int {
        guard let diff else { return 0 }
        let sides = columns.map(\.side)
        var widest = 0
        for row in rows {
            for side in sides {
                guard let (version, line) = row.line(in: side) else { continue }
                let text = version == .old ? diff.old : diff.new
                widest = max(widest, text.estimatedColumns(ofLine: line, tabWidth: Self.tabWidth))
            }
        }
        return min(widest, Self.maxLineLength + 1)
    }

    var viewportSize: NSSize { superview?.bounds.size ?? .zero }

    func updateFrame() {
        let contentWidth = rows.isEmpty ? 0 : (columns.last?.textOrigin ?? 0) + textWidth + Self.rightPadding
        let size = NSSize(width: max(viewportSize.width, contentWidth),
                          height: max(viewportSize.height, top(ofRow: rows.count)))
        if frame.size != size { setFrameSize(size) }
        onScroll()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clip = superview as? NSClipView else { return }
        clip.postsFrameChangedNotifications = true
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipFrameChanged), name: NSView.frameDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
        updateFrame()
    }

    @objc private func clipFrameChanged(_ note: Notification) {
        updateFrame()
        if mode == .split { redraw() }
    }

    private var lastScrollX: CGFloat = 0

    // The gutter stays put while the text moves, so a sideways scroll needs a full redraw.
    @objc private func clipBoundsChanged(_ note: Notification) {
        onScroll()
        guard let clip = superview as? NSClipView, clip.bounds.minX != lastScrollX else { return }
        lastScrollX = clip.bounds.minX
        redraw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopAutoscroll() }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(focusChanged), name: name, object: window)
        }
    }

    /// Whether keys go to this view now; the selection and the change bar are drawn in the accent only then.
    var isEmphasized: Bool { forcedEmphasis ?? (window?.isKeyWindow == true && window?.firstResponder === self) }
    /// Tests run in a window that is never key.
    var forcedEmphasis: Bool?

    @objc private func focusChanged(_ note: Notification) {
        hoveredLink = nil
        commentedRow = nil
        redraw()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        placeCaret()
        placeToolTip()
    }

    override func becomeFirstResponder() -> Bool {
        redraw()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        redraw()
        return super.resignFirstResponder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        resolvedColors.removeAll()
        coloredAttributes.removeAll()
        lineCache.removeAll()
        numberCache.removeAll()
    }

    // MARK: Scrolling

    private var clip: NSClipView? { superview as? NSClipView }

    var firstVisibleRow: Int {
        guard let clip, !rows.isEmpty else { return 0 }
        return min(rows.count - 1, max(0, row(atY: clip.bounds.minY)))
    }

    /// How far the top edge is below the top of `firstVisibleRow`.
    var firstVisibleOffset: CGFloat {
        guard let clip else { return 0 }
        return clip.bounds.minY - top(ofRow: firstVisibleRow)
    }

    /// The rows that show at least a part of themselves.
    var visibleRowRange: Range<Int> {
        guard let clip, !rows.isEmpty else { return 0..<0 }
        let first = max(0, row(atY: clip.bounds.minY))
        let last = min(rows.count - 1, row(atY: max(clip.bounds.minY, clip.bounds.maxY - 0.01)))
        return first <= last ? first..<(last + 1) : 0..<0
    }

    var topRow: Double { position(atY: clip?.bounds.minY ?? 0) }
    var visibleRowCount: Double {
        guard let clip else { return 0 }
        return position(atY: clip.bounds.maxY) - position(atY: clip.bounds.minY)
    }

    func scrollToRow(_ row: Int, offset: CGFloat = 0) {
        scrollTo(y: top(ofRow: row) + offset)
    }

    func scrollTo(x: CGFloat? = nil, y: CGFloat) {
        guard let clip else { return }
        let target = NSRect(x: x ?? clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    func scrollBy(dx: CGFloat = 0, dy: CGFloat = 0) {
        guard let clip else { return }
        scrollTo(x: clip.bounds.minX + dx, y: clip.bounds.minY + dy)
    }

    // MARK: Drawing

    struct LineMap {
        let length: Int                 // UTF-16 length of the line in the file
        let shownLength: Int            // UTF-16 length of the part that is shown, before any "…"
        let displayLength: Int          // UTF-16 length of what is drawn
        let tabs: [(at: Int, spaces: Int)]   // tab positions in the file's line and the spaces each became

        func displayOffset(_ offset: Int) -> Int {
            if offset >= shownLength { return displayLength }
            return offset + tabs.reduce(0) { $0 + ($1.at < offset ? $1.spaces - 1 : 0) }
        }

        func fileOffset(_ display: Int) -> Int {
            if display >= displayLength || (shownLength < length && display >= displayLength - 1) { return length }
            var shift = 0
            for tab in tabs {
                let start = tab.at + shift
                if display < start { break }
                if display < start + tab.spaces { return display - start < tab.spaces / 2 ? tab.at : tab.at + 1 }
                shift += tab.spaces - 1
            }
            return display - shift
        }
    }

    struct DisplayLine {
        let line: CTLine
        let width: CGFloat
        /// Whether every character is one column wide, so that a position needs no question to Core Text.
        let isUniform: Bool
        let map: LineMap
        var length: Int { map.length }
        func displayOffset(_ offset: Int) -> Int { map.displayOffset(offset) }
        func fileOffset(_ display: Int) -> Int { map.fileOffset(display) }
    }

    /// The longest prefix of at most `maxLineLength` UTF-16 units that does not split a character.
    private static func cut(_ text: Substring) -> Substring {
        var units = 0
        var end = text.startIndex
        for character in text {
            units += character.utf16.count
            if units > maxLineLength { break }
            end = text.index(after: end)
        }
        return text[..<end]
    }

    private func makeLine(_ text: Substring, colors: [ColoredRange]) -> DisplayLine {
        let length = text.utf16.count
        let shown = length > Self.maxLineLength ? Self.cut(text) : text
        let shownLength = shown.utf16.count
        var tabs: [(at: Int, spaces: Int)] = []
        var display: String
        if shown.utf8.contains(0x09) {
            display = ""
            var column = 0
            var offset = 0
            for scalar in shown.unicodeScalars {
                if scalar == "\t" {
                    let spaces = Self.tabWidth - column % Self.tabWidth
                    tabs.append((offset, spaces))
                    display += String(repeating: " ", count: spaces)
                    column += spaces
                } else {
                    display.unicodeScalars.append(scalar)
                    if scalar.properties.generalCategory != .nonspacingMark { column += 1 }
                }
                offset += scalar.utf16.count
            }
        } else {
            display = String(shown)
        }
        let cut = shownLength < length
        if cut { display += "\u{2026}" }
        let map = LineMap(length: length, shownLength: shownLength, displayLength: display.utf16.count, tabs: tabs)
        let attributed = NSMutableAttributedString(string: display, attributes: textAttributes)
        if cut {
            color(attributed, Theme.gutterText, NSRange(location: map.displayLength - 1, length: 1))
        } else {
            // CTLineDraw leaves the color of the last colored run in the context, and text that takes the context color would inherit it.
            if !colors.isEmpty { color(attributed, Theme.text, NSRange(location: 0, length: map.displayLength)) }
            for colored in colors where colored.range.lowerBound < colored.range.upperBound {
                let lower = map.displayOffset(colored.range.lowerBound)
                let upper = min(map.displayLength, map.displayOffset(colored.range.upperBound))
                if upper > lower { color(attributed, colored.color, NSRange(location: lower, length: upper - lower)) }
            }
        }
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let isUniform = display.utf8.count == map.displayLength && abs(width - CGFloat(map.displayLength) * charWidth) < 0.01
        return DisplayLine(line: line, width: width, isUniform: isUniform, map: map)
    }

    // Resolved in the view's own appearance: a line can be built outside `draw`, e.g. for a click.
    func resolved(_ color: NSColor) -> CGColor {
        if let known = resolvedColors[ObjectIdentifier(color)] { return known.cgColor }
        var result = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        // The color is kept so its identifier cannot be reused by another one.
        resolvedColors[ObjectIdentifier(color)] = (color, result)
        return result
    }

    /// Empties the caches before a draw that could fill them, except for what is on screen. Nothing is dropped during a
    /// draw: the second half of split mode would have to build its lines again, one query each.
    private func makeRoom(for drawn: ClosedRange<Int>) {
        // A row adds at most two lines and two numbers, and a mark is stored for both lines of a pair.
        guard max(lineCache.count, markCache.count, numberCache.count) + 4 * drawn.count > Self.cacheLimit else { return }
        var lines: Set<LineKey> = []
        var numbers: Set<Int> = []
        let sides = columns.map(\.side)
        for index in Set(visibleRowRange).union(drawn) {
            let row = rows[index]
            for side in sides {
                if let (version, line) = row.line(in: side) { lines.insert(LineKey(side: version, line: line)) }
            }
            for line in [row.oldLine, row.newLine] { if let line { numbers.insert(line + 1) } }
        }
        lineCache = lineCache.filter { lines.contains($0.key) }
        markCache = markCache.filter { lines.contains($0.key) }
        numberCache = numberCache.filter { numbers.contains($0.key) }
    }

    /// Lines closer than this are asked for in one range; a fold hides far more and splits the request.
    private static let colorGapLimit = 64

    /// Asks the color source for the lines of the rows that are about to be built, once per run of nearby lines.
    private func prepareColors(rows range: ClosedRange<Int>) {
        guard let colorSource else { return }
        var wanted: [LineSide: Set<Int>] = [:]
        for column in columns {
            for index in range {
                guard let (side, line) = rows[index].line(in: column.side), lineCache[LineKey(side: side, line: line)] == nil else { continue }
                wanted[side, default: []].insert(line)
            }
        }
        for (side, lines) in wanted {
            var runs: [Range<Int>] = []
            // Lines too long to be colored would only cost query time, so a run never includes or spans one.
            func isLong(_ line: Int) -> Bool { isTooLongToColor(side, line) }
            for line in lines.sorted() where !isLong(line) {
                if let last = runs.last, line <= last.upperBound + Self.colorGapLimit,
                   !(last.upperBound..<line).contains(where: isLong) {
                    runs[runs.count - 1] = last.lowerBound..<max(last.upperBound, line + 1)
                } else {
                    runs.append(line..<(line + 1))
                }
            }
            for run in runs {
                for (line, colors) in zip(run, colorSource(side, run)) where lines.contains(line) {
                    pendingColors[LineKey(side: side, line: line)] = colors
                }
            }
        }
    }

    private func isTooLongToColor(_ side: LineSide, _ line: Int) -> Bool {
        guard let text = side == .old ? diff?.old : diff?.new, text.count > line else { return false }
        return text[line].utf8.count > Self.maxLineLength && text[line].utf16.count > Self.maxLineLength
    }

    private func colors(for key: LineKey) -> [ColoredRange] {
        if let pending = pendingColors[key] { return pending }
        guard let colorSource, !isTooLongToColor(key.side, key.line) else { return [] }
        return colorSource(key.side, key.line..<(key.line + 1)).first ?? []
    }

    // One dictionary per color, set and not merged: a screen of code has hundreds of colored ranges.
    private func color(_ text: NSMutableAttributedString, _ color: NSColor, _ range: NSRange) {
        let key = ObjectIdentifier(color)
        let attributes = coloredAttributes[key]
            ?? [NSAttributedString.Key.font: font, Self.foreground: resolved(color)] as CFDictionary
        coloredAttributes[key] = attributes
        CFAttributedStringSetAttributes(text, CFRange(location: range.location, length: range.length), attributes, true)
    }

    /// Also for a line that no row shows.
    func displayLine(ofNew line: Int) -> DisplayLine? {
        guard let diff, line < diff.new.count else { return nil }
        let key = LineKey(side: .new, line: line)
        if let cached = lineCache[key] { return cached }
        let made = makeLine(diff.new[line], colors: colors(for: key))
        lineCache[key] = made
        return made
    }

    func displayLine(_ row: Int, in side: LineSide? = nil) -> DisplayLine? {
        guard let diff, rows.indices.contains(row), let (version, number) = rows[row].line(in: side) else { return nil }
        let key = LineKey(side: version, line: number)
        if let cached = lineCache[key] { return cached }
        guard let text = diff.line(of: rows[row], in: side) else { return nil }
        let made = makeLine(text, colors: colors(for: key))
        lineCache[key] = made
        if made.width > textWidth { widen(to: made.width) }
        return made
    }

    // A drawn line can be wider than the estimate; the frame changes after the draw, not during it.
    func widen(to width: CGFloat) {
        guard width > textWidth else { return }
        textWidth = width
        guard !frameUpdateScheduled else { return }
        frameUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.frameUpdateScheduled = false
                self?.updateFrame()
            }
        }
    }

    func numberLine(_ number: Int) -> CTLine {
        if let cached = numberCache[number] { return cached }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: textAttributes))
        numberCache[number] = line
        return line
    }

    func baseline(forRowAt top: CGFloat) -> CGFloat {
        top + ((lineHeight - (ascent + descent)) / 2).rounded() + ascent
    }

    /// Also what is not visible: macOS keeps what was drawn there, and it would scroll into view as it was.
    func redraw() { setNeedsDisplay(bounds) }

    override func draw(_ dirtyRect: NSRect) {
        defer { pendingColors.removeAll() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(resolved(Theme.background))
        ctx.fill(dirtyRect)
        guard !rows.isEmpty else { return }

        let first = max(0, row(atY: dirtyRect.minY))
        let last = min(rows.count - 1, row(atY: max(dirtyRect.minY, dirtyRect.maxY - 0.01)))
        guard first <= last else { return }
        makeRoom(for: first...last)
        prepareColors(rows: first...last)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        drawRows(first...last, in: dirtyRect, ctx)
        drawMarkedText(ctx)
    }
}
