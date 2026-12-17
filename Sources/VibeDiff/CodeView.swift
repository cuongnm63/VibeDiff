import AppKit
import CoreText
import VibeDiffCore

/// A color for part of a line; the range is in UTF-16 units of the line as it is in the file.
struct ColoredRange {
    let range: Range<Int>
    let color: NSColor
}

/// Draws the unified diff of one file. It lives in a scroll view; only rows in the area being drawn get a `CTLine`.
final class CodeView: NSView {
    static let tabWidth = 4
    static let maxLineLength = 2000
    private static let cacheLimit = 1000
    private static let rightPadding: CGFloat = 24

    /// Task 7 supplies syntax colors here; they are applied by the one place that builds a line.
    var colorRanges: (_ line: Substring) -> [ColoredRange] = { _ in [] }
    var onToggleFold: ((Int) -> Void)?

    private let font = Theme.codeFont()
    // Without this, CTLineDraw ignores the context's fill color and draws black.
    private static let fromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
    private static let foreground = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    private lazy var textAttributes: [NSAttributedString.Key: Any] = [.font: font, Self.fromContext: true]
    private let lineHeight = Theme.lineHeight
    let charWidth: CGFloat
    private let ascent: CGFloat
    private let descent: CGFloat

    private(set) var diff: FileDiff?
    private(set) var rows: [DiffRow] = []
    private var anchor: TextPosition?
    private var head: TextPosition?
    private var numberDigits = 1
    private(set) var gutterWidth: CGFloat = 0
    private static let textInset: CGFloat = 8
    var textOrigin: CGFloat { gutterWidth + Self.textInset }
    private var contentWidth: CGFloat = 0
    private var frameUpdateScheduled = false
    private var lineCache: [Int: DisplayLine] = [:]
    private var numberCache: [Int: CTLine] = [:]
    private lazy var plusLine = CTLineCreateWithAttributedString(NSAttributedString(string: "+", attributes: textAttributes))
    private lazy var minusLine = CTLineCreateWithAttributedString(NSAttributedString(string: "-", attributes: textAttributes))
    private var autoscrollTimer: Timer?
    private var dragWindowPoint: NSPoint?

    private(set) var drawCount = 0
    var drawDurations: [Double]?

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
        lineCache.removeAll()
        numberCache.removeAll()
        computeGutter()
        contentWidth = textOrigin + CGFloat(estimatedColumns()) * charWidth + Self.rightPadding
        updateFrame()
        setNeedsDisplay(bounds)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    func clear() {
        diff = nil
        rows = []
        anchor = nil
        head = nil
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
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

    func scrollToRow(_ row: Int, offset: CGFloat = 0) {
        scrollTo(y: CGFloat(row) * lineHeight + offset)
    }

    private func scrollTo(x: CGFloat? = nil, y: CGFloat) {
        guard let clip else { return }
        let target = NSRect(x: x ?? clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private func scrollBy(dx: CGFloat = 0, dy: CGFloat = 0) {
        guard let clip else { return }
        scrollTo(x: clip.bounds.minX + dx, y: clip.bounds.minY + dy)
    }

    // MARK: Drawing

    private struct DisplayLine {
        let line: CTLine
        let width: CGFloat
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

    private func makeLine(_ text: Substring) -> DisplayLine {
        let length = text.utf16.count
        var shown = text
        if length > Self.maxLineLength {
            let cut = text.utf16.index(text.utf16.startIndex, offsetBy: Self.maxLineLength)
            shown = text[..<cut]
        }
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
        let attributed = NSMutableAttributedString(string: display, attributes: textAttributes)
        if cut {
            color(attributed, Theme.gutterText, NSRange(location: display.utf16.count - 1, length: 1))
        } else {
            let probe = DisplayLine(line: CTLineCreateWithAttributedString(attributed), width: 0, length: length,
                                    shownLength: shownLength, displayLength: display.utf16.count, tabs: tabs)
            for colored in colorRanges(text) where colored.range.lowerBound < colored.range.upperBound {
                let lower = probe.displayOffset(colored.range.lowerBound)
                let upper = min(probe.displayLength, probe.displayOffset(colored.range.upperBound))
                if upper > lower {
                    color(attributed, colored.color, NSRange(location: lower, length: upper - lower))
                }
            }
        }
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return DisplayLine(line: line, width: width, length: length, shownLength: shownLength,
                           displayLength: display.utf16.count, tabs: tabs)
    }

    private func color(_ text: NSMutableAttributedString, _ color: NSColor, _ range: NSRange) {
        text.addAttributes([Self.fromContext: false, Self.foreground: color.cgColor], range: range)
    }

    private func displayLine(_ row: Int) -> DisplayLine? {
        if let cached = lineCache[row] { return cached }
        guard let diff, rows.indices.contains(row), let text = diff.line(of: rows[row]) else { return nil }
        if lineCache.count >= Self.cacheLimit { lineCache.removeAll(keepingCapacity: true) }
        let made = makeLine(text)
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
        let started = drawDurations == nil ? 0 : CACurrentMediaTime()
        defer {
            drawCount += 1
            if drawDurations != nil { drawDurations?.append((CACurrentMediaTime() - started) * 1000) }
        }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(Theme.background.cgColor)
        ctx.fill(dirtyRect)
        guard !rows.isEmpty else { return }

        let first = max(0, Int(dirtyRect.minY / lineHeight))
        let last = min(rows.count - 1, Int(max(dirtyRect.minY, dirtyRect.maxY - 0.01) / lineHeight))
        guard first <= last else { return }
        let visible = visibleRect
        let gutterX = visible.minX
        let textArea = CGRect(x: gutterX + gutterWidth, y: dirtyRect.minY, width: max(0, visible.width - gutterWidth), height: dirtyRect.height)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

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
                ctx.setFillColor(Theme.selection.cgColor)
                ctx.fill(CGRect(x: x0, y: top, width: max(0, x1 - x0), height: lineHeight))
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
        ctx.setFillColor(Theme.separator.cgColor)
        ctx.fill(CGRect(x: gutterX + gutterWidth - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height))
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

// MARK: Selection, mouse and keyboard

extension CodeView: NSUserInterfaceValidations {
    private var ordered: (TextPosition, TextPosition)? {
        guard let anchor, let head, anchor != head else { return nil }
        return anchor < head ? (anchor, head) : (head, anchor)
    }

    var hasSelection: Bool { ordered != nil }
    fileprivate var selectionEnd: TextPosition? { ordered?.1 }
    var selectedString: String {
        guard let (start, end) = ordered, let diff else { return "" }
        return diff.selectedText(rows, from: start, to: end)
    }

    fileprivate func lineLength(_ row: Int) -> Int {
        guard rows.indices.contains(row) else { return 0 }
        return diff?.line(of: rows[row])?.utf16.count ?? 0
    }

    fileprivate func selectionRange(inRow row: Int) -> (Int, Int)? {
        guard let (start, end) = ordered, row >= start.row, row <= end.row, !rows.isEmpty,
              case let length = lineLength(row), diff?.line(of: rows[row]) != nil else { return nil }
        let lower = row == start.row ? min(start.utf16Offset, length) : 0
        let upper = row == end.row ? min(end.utf16Offset, length) : length
        return lower < upper || row < end.row ? (lower, upper) : nil
    }

    func setSelection(from: TextPosition, to: TextPosition) {
        anchor = from
        head = to
        setNeedsDisplay(visibleRect)
    }

    func clearSelection() {
        guard anchor != nil || head != nil else { return }
        anchor = nil
        head = nil
        setNeedsDisplay(visibleRect)
    }

    func position(at point: NSPoint) -> TextPosition {
        guard !rows.isEmpty else { return TextPosition(row: 0, utf16Offset: 0) }
        if point.y < 0 { return TextPosition(row: 0, utf16Offset: 0) }
        let last = rows.count - 1
        if point.y >= CGFloat(rows.count) * lineHeight { return TextPosition(row: last, utf16Offset: lineLength(last)) }
        let row = Int(point.y / lineHeight)
        guard let line = displayLine(row) else { return TextPosition(row: row, utf16Offset: 0) }
        let x = point.x - textOrigin
        if x <= 0 { return TextPosition(row: row, utf16Offset: 0) }
        if x >= line.width { return TextPosition(row: row, utf16Offset: line.length) }
        let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: x, y: 0))
        return TextPosition(row: row, utf16Offset: index == kCFNotFound ? line.length : line.fileOffset(index))
    }

    private func foldID(at point: NSPoint) -> Int? {
        let row = Int(point.y / lineHeight)
        guard point.y >= 0, rows.indices.contains(row), case .fold(let id, _) = rows[row] else { return nil }
        return id
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let id = foldID(at: point) {
            onToggleFold?(id)
            return
        }
        let position = position(at: point)
        guard !rows.isEmpty, let diff else { return }
        switch event.clickCount {
        case 1:
            if event.modifierFlags.contains(.shift), anchor != nil {
                head = position
            } else {
                anchor = position
                head = position
            }
        case 2:
            guard let line = diff.line(of: rows[position.row]) else { return }
            let range = TextWords.range(in: line, containing: position.utf16Offset)
            anchor = TextPosition(row: position.row, utf16Offset: range.lowerBound)
            head = TextPosition(row: position.row, utf16Offset: range.upperBound)
        default:
            guard diff.line(of: rows[position.row]) != nil else { return }
            anchor = TextPosition(row: position.row, utf16Offset: 0)
            head = TextPosition(row: position.row, utf16Offset: lineLength(position.row))
        }
        setNeedsDisplay(visibleRect)
    }

    override func mouseDragged(with event: NSEvent) {
        dragWindowPoint = event.locationInWindow
        extendSelectionToDragPoint()
        updateAutoscroll()
    }

    override func mouseUp(with event: NSEvent) {
        dragWindowPoint = nil
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
    }

    private func extendSelectionToDragPoint() {
        guard let windowPoint = dragWindowPoint, anchor != nil else { return }
        let position = position(at: convert(windowPoint, from: nil))
        if position != head {
            head = position
            setNeedsDisplay(visibleRect)
        }
    }

    private func updateAutoscroll() {
        guard let windowPoint = dragWindowPoint else { return }
        let outside = scrollDistance(for: convert(windowPoint, from: nil)) != .zero
        if outside, autoscrollTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autoscrollTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            autoscrollTimer = timer
        } else if !outside {
            autoscrollTimer?.invalidate()
            autoscrollTimer = nil
        }
    }

    private func scrollDistance(for point: NSPoint) -> CGPoint {
        let visible = visibleRect
        func distance(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            value < low ? value - low : (value > high ? value - high : 0)
        }
        return CGPoint(x: distance(point.x, visible.minX + gutterWidth, visible.maxX), y: distance(point.y, visible.minY, visible.maxY))
    }

    /// Scrolls while the pointer stays outside the view, even when it does not move.
    func autoscrollTick() {
        guard let windowPoint = dragWindowPoint else { return }
        let distance = scrollDistance(for: convert(windowPoint, from: nil))
        func speed(_ value: CGFloat) -> CGFloat { value == 0 ? 0 : (value < 0 ? -1 : 1) * (4 + min(abs(value), 120) * 0.4) }
        scrollBy(dx: speed(distance.x), dy: speed(distance.y))
        extendSelectionToDragPoint()
        updateAutoscroll()
    }

    override func keyDown(with event: NSEvent) {
        let page = max(lineHeight, visibleRect.height - 2 * lineHeight)
        switch event.keyCode {
        case 126: scrollBy(dy: -lineHeight)
        case 125: scrollBy(dy: lineHeight)
        case 123: scrollBy(dx: -charWidth * 4)
        case 124: scrollBy(dx: charWidth * 4)
        case 116: scrollBy(dy: -page)
        case 121: scrollBy(dy: page)
        case 115: scrollTo(y: 0)
        case 119: scrollTo(y: frame.height)
        default: super.keyDown(with: event)
        }
    }

    override func selectAll(_ sender: Any?) {
        guard let last = rows.indices.last else { return }
        setSelection(from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: last, utf16Offset: lineLength(last)))
    }

    @objc func copy(_ sender: Any?) {
        let text = selectedString
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): hasSelection
        case #selector(selectAll(_:)): !rows.isEmpty
        default: true
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Code" }

    override func accessibilityValue() -> Any? {
        guard let diff, !rows.isEmpty else { return "" }
        let visible = visibleRect
        let first = max(0, Int(visible.minY / lineHeight))
        let last = min(rows.count - 1, Int(visible.maxY / lineHeight))
        guard first <= last else { return "" }
        return rows[first...last].compactMap { diff.line(of: $0).map(String.init) }.joined(separator: "\n")
    }

    /// The text of the visible rows, for tests and VoiceOver.
    var visibleText: String { accessibilityValue() as? String ?? "" }
}
