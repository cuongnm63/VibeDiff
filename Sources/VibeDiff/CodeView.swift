import AppKit
import CoreText
import VibeDiffCore

/// A color for part of a line; the range is in UTF-16 units of the line as it is in the file.
struct ColoredRange {
    let range: Range<Int>
    let color: NSColor
}

enum LineSide { case old, new }

typealias ColorSource = (_ side: LineSide, _ lines: Range<Int>) -> [[ColoredRange]]

/// Draws the unified diff of one file. It lives in a scroll view; only rows in the area being drawn get a `CTLine`.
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
    var changeBarColor = Theme.changeBar

    /// The rows of the change the keyboard reached last; drawn as a bar at the left edge of the gutter.
    var markedChange: Range<Int>? {
        didSet { if markedChange != oldValue { setNeedsDisplay(visibleRect) } }
    }

    private let font = Theme.codeFont()
    // Without this, CTLineDraw ignores the context's fill color and draws black.
    private static let fromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
    private static let foreground = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    private lazy var textAttributes: [NSAttributedString.Key: Any] = [.font: font, Self.fromContext: true]
    let lineHeight = Theme.lineHeight
    let charWidth: CGFloat
    let ascent: CGFloat
    let descent: CGFloat

    private(set) var diff: FileDiff?
    private(set) var rows: [DiffRow] = []
    var anchor: TextPosition?
    var head: TextPosition?
    private var numberDigits = 1
    private(set) var gutterWidth: CGFloat = 0
    private static let textInset: CGFloat = 8
    var textOrigin: CGFloat { gutterWidth + Self.textInset }
    private var contentWidth: CGFloat = 0
    private var frameUpdateScheduled = false
    private var lineCache: [Int: DisplayLine] = [:]
    private var pendingColors: [Int: [ColoredRange]] = [:]
    private var numberCache: [Int: CTLine] = [:]
    private var resolvedColors: [ObjectIdentifier: (color: NSColor, cgColor: CGColor)] = [:]
    private lazy var plusLine = CTLineCreateWithAttributedString(NSAttributedString(string: "+", attributes: textAttributes))
    private lazy var minusLine = CTLineCreateWithAttributedString(NSAttributedString(string: "-", attributes: textAttributes))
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
        computeGutter()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    // MARK: Content

    func show(_ diff: FileDiff, rows: [DiffRow]) {
        let sameText = self.diff.map { $0.old == diff.old && $0.new == diff.new } ?? false
        let previousRows = self.rows
        func moved(_ position: TextPosition?) -> TextPosition? {
            guard sameText, let position, previousRows.indices.contains(position.row),
                  let index = rows.firstIndex(of: previousRows[position.row]) else { return nil }
            return TextPosition(row: index, utf16Offset: position.utf16Offset)
        }
        let newAnchor = moved(anchor)
        let newHead = moved(head)
        self.diff = diff
        self.rows = rows
        (anchor, head) = newAnchor != nil && newHead != nil ? (newAnchor, newHead) : (nil, nil)
        markedChange = nil
        lineCache.removeAll()
        numberCache.removeAll()
        computeGutter()
        contentWidth = textOrigin + CGFloat(estimatedColumns()) * charWidth + Self.rightPadding
        updateFrame()
        setNeedsDisplay(bounds)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// Call when the colors the source would return changed.
    func invalidateColors() {
        lineCache.removeAll()
        setNeedsDisplay(visibleRect)
    }

    func clear() {
        stopAutoscroll()
        diff = nil
        rows = []
        anchor = nil
        head = nil
        markedChange = nil
        lineCache.removeAll()
        numberCache.removeAll()
        contentWidth = 0
        updateFrame()
        setNeedsDisplay(bounds)
    }

    private func computeGutter() {
        let largest = max(diff?.old.count ?? 0, diff?.new.count ?? 0, 1)
        numberDigits = String(largest).count
        let numbers = CGFloat(numberDigits) * charWidth
        gutterWidth = ceil(10 + numbers + 12 + numbers + 12 + charWidth + 12)
    }

    private func estimatedColumns() -> Int {
        guard let diff else { return 0 }
        var widest = 0
        for row in rows {
            switch row {
            case .context(_, let new), .added(let new):
                widest = max(widest, diff.new.estimatedColumns(ofLine: new, tabWidth: Self.tabWidth))
            case .removed(let old):
                widest = max(widest, diff.old.estimatedColumns(ofLine: old, tabWidth: Self.tabWidth))
            case .fold: break
            }
        }
        return min(widest, Self.maxLineLength + 1)
    }

    private var viewportSize: NSSize { superview?.bounds.size ?? .zero }

    private func updateFrame() {
        let size = NSSize(width: max(viewportSize.width, contentWidth),
                          height: max(viewportSize.height, CGFloat(rows.count) * lineHeight))
        if frame.size != size { setFrameSize(size) }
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

    @objc private func clipFrameChanged(_ note: Notification) { updateFrame() }

    private var lastScrollX: CGFloat = 0

    // The gutter stays put while the text moves, so a sideways scroll needs a full redraw.
    @objc private func clipBoundsChanged(_ note: Notification) {
        guard let clip = superview as? NSClipView, clip.bounds.minX != lastScrollX else { return }
        lastScrollX = clip.bounds.minX
        setNeedsDisplay(visibleRect)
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

    @objc private func focusChanged(_ note: Notification) { setNeedsDisplay(visibleRect) }

    override func becomeFirstResponder() -> Bool {
        setNeedsDisplay(visibleRect)
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        setNeedsDisplay(visibleRect)
        return super.resignFirstResponder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        resolvedColors.removeAll()
        lineCache.removeAll()
        numberCache.removeAll()
    }

    // MARK: Scrolling

    private var clip: NSClipView? { superview as? NSClipView }

    var firstVisibleRow: Int {
        guard let clip, !rows.isEmpty else { return 0 }
        return min(rows.count - 1, max(0, Int(clip.bounds.minY / lineHeight)))
    }

    /// How far the top edge is below the top of `firstVisibleRow`.
    var firstVisibleOffset: CGFloat {
        guard let clip else { return 0 }
        return clip.bounds.minY - CGFloat(firstVisibleRow) * lineHeight
    }

    /// The rows that show at least a part of themselves.
    var visibleRowRange: Range<Int> {
        guard let clip, !rows.isEmpty else { return 0..<0 }
        let first = max(0, Int(clip.bounds.minY / lineHeight))
        let last = min(rows.count - 1, Int(max(clip.bounds.minY, clip.bounds.maxY - 0.01) / lineHeight))
        return first <= last ? first..<(last + 1) : 0..<0
    }

    var topRow: Double { Double((clip?.bounds.minY ?? 0) / lineHeight) }
    var visibleRowCount: Double { Double((clip?.bounds.height ?? 0) / lineHeight) }

    func scrollToRow(_ row: Int, offset: CGFloat = 0) {
        scrollTo(y: CGFloat(row) * lineHeight + offset)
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
        return DisplayLine(line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), map: map)
    }

    // Resolved in the view's own appearance: a line can be built outside `draw`, e.g. for a click.
    private func resolved(_ color: NSColor) -> CGColor {
        if let known = resolvedColors[ObjectIdentifier(color)] { return known.cgColor }
        var result = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        // The color is kept so its identifier cannot be reused by another one.
        resolvedColors[ObjectIdentifier(color)] = (color, result)
        return result
    }

    private func sideAndLine(_ row: DiffRow) -> (LineSide, Int)? {
        switch row {
        case .context(_, let new), .added(let new): (.new, new)
        case .removed(let old): (.old, old)
        case .fold: nil
        }
    }

    /// Lines closer than this are asked for in one range; a fold hides far more and splits the request.
    private static let colorGapLimit = 64

    /// Asks the color source for the lines of the rows that are about to be built, once per run of nearby lines.
    private func prepareColors(rows range: ClosedRange<Int>) {
        guard let colorSource else { return }
        var wanted: [LineSide: [(row: Int, line: Int)]] = [:]
        for index in range where lineCache[index] == nil {
            if let (side, line) = sideAndLine(rows[index]) { wanted[side, default: []].append((index, line)) }
        }
        for (side, entries) in wanted {
            var runs: [Range<Int>] = []
            // Lines too long to be colored would only cost query time, so a run never includes or spans one.
            func isLong(_ line: Int) -> Bool { isTooLongToColor(side, line) }
            for line in entries.map(\.line).sorted() where !isLong(line) {
                if let last = runs.last, line <= last.upperBound + Self.colorGapLimit,
                   !(last.upperBound..<line).contains(where: isLong) {
                    runs[runs.count - 1] = last.lowerBound..<max(last.upperBound, line + 1)
                } else {
                    runs.append(line..<(line + 1))
                }
            }
            for run in runs {
                let colors = colorSource(side, run)
                for (row, line) in entries where run.contains(line) && colors.indices.contains(line - run.lowerBound) {
                    pendingColors[row] = colors[line - run.lowerBound]
                }
            }
        }
    }

    private func isTooLongToColor(_ side: LineSide, _ line: Int) -> Bool {
        guard let text = side == .old ? diff?.old : diff?.new, text.count > line else { return false }
        return text[line].utf8.count > Self.maxLineLength && text[line].utf16.count > Self.maxLineLength
    }

    private func colors(forRow row: Int) -> [ColoredRange] {
        if let pending = pendingColors[row] { return pending }
        guard let colorSource, let (side, line) = sideAndLine(rows[row]), !isTooLongToColor(side, line) else { return [] }
        return colorSource(side, line..<(line + 1)).first ?? []
    }

    private func color(_ text: NSMutableAttributedString, _ color: NSColor, _ range: NSRange) {
        text.addAttributes([Self.fromContext: false, Self.foreground: resolved(color)], range: range)
    }

    func displayLine(_ row: Int) -> DisplayLine? {
        if let cached = lineCache[row] { return cached }
        guard let diff, rows.indices.contains(row), let text = diff.line(of: rows[row]) else { return nil }
        if lineCache.count >= Self.cacheLimit { lineCache.removeAll(keepingCapacity: true) }
        let made = makeLine(text, colors: colors(forRow: row))
        lineCache[row] = made
        if textOrigin + made.width + Self.rightPadding > contentWidth { widen(to: textOrigin + made.width + Self.rightPadding) }
        return made
    }

    // A drawn line can be wider than the estimate; the frame changes after the draw, not during it.
    private func widen(to width: CGFloat) {
        contentWidth = width
        guard !frameUpdateScheduled else { return }
        frameUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.frameUpdateScheduled = false
                self?.updateFrame()
            }
        }
    }

    private func numberLine(_ number: Int) -> CTLine {
        if let cached = numberCache[number] { return cached }
        if numberCache.count >= Self.cacheLimit { numberCache.removeAll(keepingCapacity: true) }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: textAttributes))
        numberCache[number] = line
        return line
    }

    private func baseline(forRowAt top: CGFloat) -> CGFloat {
        top + ((lineHeight - (ascent + descent)) / 2).rounded() + ascent
    }

    private func tint(_ row: DiffRow) -> NSColor? {
        switch row {
        case .added: Theme.addedRow
        case .removed: Theme.removedRow
        case .fold: Theme.foldRow
        case .context: nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { pendingColors.removeAll() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(Theme.background.cgColor)
        ctx.fill(dirtyRect)
        guard !rows.isEmpty else { return }

        let first = max(0, Int(dirtyRect.minY / lineHeight))
        let last = min(rows.count - 1, Int(max(dirtyRect.minY, dirtyRect.maxY - 0.01) / lineHeight))
        guard first <= last else { return }
        prepareColors(rows: first...last)
        let visible = visibleRect
        let gutterX = visible.minX
        let textArea = CGRect(x: gutterX + gutterWidth, y: dirtyRect.minY, width: max(0, visible.width - gutterWidth), height: dirtyRect.height)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let emphasized = isEmphasized

        for index in first...last {
            guard let color = tint(rows[index]) else { continue }
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: dirtyRect.minX, y: CGFloat(index) * lineHeight, width: dirtyRect.width, height: lineHeight))
        }

        ctx.saveGState()
        ctx.clip(to: textArea)
        for index in first...last {
            let top = CGFloat(index) * lineHeight
            if let (lower, upper) = selectionRange(inRow: index), let line = displayLine(index) {
                let x0 = textOrigin + CTLineGetOffsetForStringIndex(line.line, line.displayOffset(lower), nil)
                var x1 = textOrigin + CTLineGetOffsetForStringIndex(line.line, line.displayOffset(upper), nil)
                if upper >= line.length, index != selectionEnd?.row { x1 += charWidth / 2 }
                ctx.setFillColor((emphasized ? Theme.selection : Theme.inactiveSelection).cgColor)
                // Right-to-left text puts the end of the range left of its start.
                ctx.fill(CGRect(x: min(x0, x1), y: top, width: max(1, abs(x1 - x0)), height: lineHeight))
            }
            guard let line = displayLine(index) else { continue }
            ctx.setFillColor(Theme.text.cgColor)
            ctx.textPosition = CGPoint(x: textOrigin, y: baseline(forRowAt: top))
            CTLineDraw(line.line, ctx)
        }
        ctx.restoreGState()

        for index in first...last {
            let top = CGFloat(index) * lineHeight
            let row = rows[index]
            ctx.setFillColor((tint(row) ?? Theme.background).cgColor)
            ctx.fill(CGRect(x: gutterX, y: top, width: gutterWidth, height: lineHeight))
            if case .fold(_, let count) = row {
                drawFold(count: count, top: top, in: visible, ctx)
                continue
            }
            drawGutter(row, top: top, gutterX: gutterX, ctx)
        }
        if let marked = markedChange {
            let lower = max(first, marked.lowerBound)
            let upper = min(last + 1, marked.upperBound)
            if lower < upper { drawChangeBar(rows: lower..<upper, emphasized: emphasized, gutterX: gutterX, ctx) }
        }
        ctx.setFillColor(Theme.separator.cgColor)
        ctx.fill(CGRect(x: gutterX + gutterWidth - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height))
    }

    private func drawChangeBar(rows: Range<Int>, emphasized: Bool, gutterX: CGFloat, _ ctx: CGContext) {
        // Not cached: the accent color can change while the app runs.
        var color = Theme.changeBarInactive.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = (emphasized ? changeBarColor : Theme.changeBarInactive).cgColor
        }
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: gutterX, y: CGFloat(rows.lowerBound) * lineHeight, width: 3, height: CGFloat(rows.count) * lineHeight))
    }

    private func drawGutter(_ row: DiffRow, top: CGFloat, gutterX: CGFloat, _ ctx: CGContext) {
        let numberWidth = CGFloat(numberDigits) * charWidth
        let oldRight = gutterX + 10 + numberWidth
        let newRight = oldRight + 12 + numberWidth
        let y = baseline(forRowAt: top)
        func number(_ value: Int, right: CGFloat) {
            let digits = CGFloat(String(value).count)
            ctx.setFillColor(Theme.gutterText.cgColor)
            ctx.textPosition = CGPoint(x: right - digits * charWidth, y: y)
            CTLineDraw(numberLine(value), ctx)
        }
        var sign: (CTLine, NSColor)?
        switch row {
        case .context(let old, let new):
            number(old + 1, right: oldRight)
            number(new + 1, right: newRight)
        case .removed(let old):
            number(old + 1, right: oldRight)
            sign = (minusLine, Theme.removedMark)
        case .added(let new):
            number(new + 1, right: newRight)
            sign = (plusLine, Theme.addedMark)
        case .fold: break
        }
        if let (symbol, color) = sign {
            ctx.setFillColor(color.cgColor)
            ctx.textPosition = CGPoint(x: newRight + 12, y: y)
            CTLineDraw(symbol, ctx)
        }
    }

    private func drawFold(count: Int, top: CGFloat, in visible: NSRect, _ ctx: CGContext) {
        let text = "\u{22EF} \(count) unchanged \(count == 1 ? "line" : "lines") \u{22EF}"
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: textAttributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let area = visible.minX + gutterWidth
        ctx.setFillColor(Theme.gutterText.cgColor)
        ctx.textPosition = CGPoint(x: area + max(12, (visible.maxX - area - width) / 2), y: baseline(forRowAt: top))
        CTLineDraw(line, ctx)
    }
}
