import AppKit
import CoreText
import VibeDiffCore

// MARK: Selection, mouse and keyboard

extension CodeView: NSUserInterfaceValidations {
    var ordered: (TextPosition, TextPosition)? {
        guard let anchor, let head, anchor != head else { return nil }
        return anchor < head ? (anchor, head) : (head, anchor)
    }

    var hasSelection: Bool { ordered != nil }
    var selectionEnd: TextPosition? { ordered?.1 }
    /// The selection in `layout.all`. To the end of a line that stands for a collapsed block, it takes the block too.
    var wholeSelection: (TextPosition, TextPosition)? {
        guard let (start, end) = ordered else { return nil }
        let from = TextPosition(row: layout.origin(of: start.row), utf16Offset: start.utf16Offset)
        if layout.blocks[end.row] != nil, end.utf16Offset >= lineLength(end.row) {
            return (from, TextPosition(row: layout.origin(of: end.row + 1) - 1, utf16Offset: .max))
        }
        return (from, TextPosition(row: layout.origin(of: end.row), utf16Offset: end.utf16Offset))
    }

    var selectedString: String {
        guard let (start, end) = wholeSelection, let diff else { return "" }
        return diff.selectedText(layout.all, in: selectionColumn.side, from: start, to: end)
    }

    func lineLength(_ row: Int) -> Int {
        guard rows.indices.contains(row) else { return 0 }
        return diff?.line(of: rows[row], in: selectionColumn.side)?.utf16.count ?? 0
    }

    func selectionRange(inRow row: Int) -> (Int, Int)? {
        guard let (start, end) = ordered, row >= start.row, row <= end.row, !rows.isEmpty,
              let length = diff?.line(of: rows[row], in: selectionColumn.side)?.utf16.count else { return nil }
        let lower = row == start.row ? min(start.utf16Offset, length) : 0
        let upper = row == end.row ? min(end.utf16Offset, length) : length
        return lower < upper || row < end.row ? (lower, upper) : nil
    }

    func setSelection(from: TextPosition, to: TextPosition) {
        anchor = from
        head = to
        redraw()
    }

    func clearSelection() {
        guard anchor != nil || head != nil else { return }
        hideSendButton()
        anchor = nil
        head = nil
        redraw()
    }

    /// The position nearest to a point, in the half that has the selection.
    func position(at point: NSPoint) -> TextPosition {
        guard !rows.isEmpty else { return TextPosition(row: 0, utf16Offset: 0) }
        if point.y < 0 { return TextPosition(row: 0, utf16Offset: 0) }
        let last = rows.count - 1
        if point.y >= top(ofRow: rows.count) { return TextPosition(row: last, utf16Offset: lineLength(last)) }
        let row = row(atY: point.y)
        let column = selectionColumn
        guard let line = displayLine(row, in: column.side) else { return TextPosition(row: row, utf16Offset: 0) }
        // The gutter does not move when the text scrolls under it, so it stands for column 0.
        // A pointer over the other half must not reach text that is hidden behind it.
        let x = (column.side == nil ? point.x : min(point.x, column.maxX)) - column.textOrigin
        if x <= 0 || point.x < column.textMinX { return TextPosition(row: row, utf16Offset: 0) }
        if x >= line.width { return TextPosition(row: row, utf16Offset: line.length) }
        return TextPosition(row: row, utf16Offset: offset(atX: x, in: line))
    }

    /// The position in a line that is nearest to `x`, counted from where lines begin.
    func offset(atX x: CGFloat, in line: DisplayLine) -> Int {
        if x <= 0 { return 0 }
        if x >= line.width { return line.length }
        let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: x, y: 0))
        return index == kCFNotFound ? line.length : line.fileOffset(index)
    }

    private func foldID(at point: NSPoint) -> Int? {
        let row = row(atY: point.y)
        guard point.y >= 0, rows.indices.contains(row), case .fold(let id, _) = rows[row] else { return nil }
        return id
    }

    override func mouseDown(with event: NSEvent) {
        dropMarkedText()
        window?.makeFirstResponder(self)
        hideSendButton()
        let point = convert(event.locationInWindow, from: nil)
        let spot = spot(at: point)
        // The later clicks of a double-click on a fold land on the rows it just opened or moved.
        if event.clickCount == 1 { lastFoldClick = nil }
        if event.clickCount > 1, let last = lastFoldClick, event.timestamp - last <= NSEvent.doubleClickInterval {
            isTrackingDrag = false
            lastFoldClick = event.timestamp
            return
        }
        if let id = foldID(at: point) {
            isTrackingDrag = false
            lastFoldClick = event.timestamp
            onToggleFold?(id)
            return
        }
        if event.clickCount == 1, !event.modifierFlags.contains(.shift), let spot {
            isTrackingDrag = false
            lastFoldClick = event.timestamp
            switch spot {
            case .block(let header): onToggleBlock?(header)
            case .usages(let line, let area): onShowUsages?(line, area)
            case .commit(let id): onShowCommit?(id)
            case .comment(let key, let area): onComment?(key, area)
            case .change(let index): onOpenChange?(index)
            }
            return
        }
        if event.clickCount == 1, Self.followsLinks(event.modifierFlags), let shown = link(at: point) {
            isTrackingDrag = false
            lastFoldClick = event.timestamp
            hoveredLink = nil
            onOpenLink?(shown.link, shown.area)
            return
        }
        isTrackingDrag = true
        goalX = nil
        let extends = event.clickCount == 1 && event.modifierFlags.contains(.shift) && anchor != nil
        if !extends, let side = column(at: point).side { selectionSide = side }
        let position = position(at: point)
        guard !rows.isEmpty, let diff else { return }
        switch event.clickCount {
        case 1:
            if !extends { anchor = position }
            head = position
        case 2:
            guard let line = diff.line(of: rows[position.row], in: selectionColumn.side) else { return }
            let range = TextWords.range(in: line, containing: position.utf16Offset)
            anchor = TextPosition(row: position.row, utf16Offset: range.lowerBound)
            head = TextPosition(row: position.row, utf16Offset: range.upperBound)
        default:
            guard diff.line(of: rows[position.row], in: selectionColumn.side) != nil else { return }
            anchor = TextPosition(row: position.row, utf16Offset: 0)
            head = TextPosition(row: position.row, utf16Offset: lineLength(position.row))
        }
        redraw()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingDrag else { return }
        dragWindowPoint = event.locationInWindow
        extendSelectionToDragPoint()
        updateAutoscroll()
    }

    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }

    override func mouseUp(with event: NSEvent) {
        if isTrackingDrag, !hasSelection, event.clickCount == 1 { caretStopped() }
        isTrackingDrag = false
        dragWindowPoint = nil
        stopAutoscroll()
        if hasSelection { placeSendButton() }
    }

    func stopAutoscroll() {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
    }

    var isAutoscrolling: Bool { autoscrollTimer != nil }

    private func extendSelectionToDragPoint() {
        guard let windowPoint = dragWindowPoint, anchor != nil else { return }
        let position = position(at: convert(windowPoint, from: nil))
        if position != head {
            head = position
            redraw()
        }
    }

    private func updateAutoscroll() {
        guard let windowPoint = dragWindowPoint else { return }
        let outside = scrollDistance(for: convert(windowPoint, from: nil)) != .zero
        if outside, autoscrollTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
                guard let self else { return timer.invalidate() }
                MainActor.assumeIsolated { self.autoscrollTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            autoscrollTimer = timer
        } else if !outside {
            stopAutoscroll()
        }
    }

    private func scrollDistance(for point: NSPoint) -> CGPoint {
        let visible = visibleRect
        func distance(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            value < low ? value - low : (value > high ? value - high : 0)
        }
        let column = selectionColumn
        // A drag that drifts over the line between the halves scrolls sideways only after the width of a gutter.
        let low = column.side == .new ? column.textMinX - gutterWidth : column.textMinX
        let high = column.side == .old ? column.maxX + gutterWidth : column.maxX
        return CGPoint(x: distance(point.x, low, high), y: distance(point.y, visible.minY, visible.maxY))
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
        if event.keyCode == 51, event.modifierFlags.intersection([.shift, .option, .command, .control]) == .command, !isEditable, let onDelete { return onDelete() }
        if typeKey(event) { return }
        if isEditable || !moveCaret(with: event) { super.keyDown(with: event) }
    }

    override func selectAll(_ sender: Any?) {
        guard let last = rows.indices.last else { return }
        setSelection(from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: last, utf16Offset: lineLength(last)))
        placeSendButton()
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
        case #selector(cut(_:)), #selector(paste(_:)), #selector(duplicateLines(_:)), #selector(toggleComment(_:)): isEditable
        case #selector(undo(_:)): isEditable && canUndo(true)
        case #selector(redo(_:)): isEditable && canUndo(false)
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
        let first = max(0, row(atY: visible.minY))
        let last = min(rows.count - 1, row(atY: visible.maxY))
        guard first <= last else { return "" }
        return rows[first...last].flatMap { row -> [Substring] in
            if case .changed = row { return [LineSide.old, .new].compactMap { diff.line(of: row, in: $0) } }
            return diff.line(of: row).map { [$0] } ?? []
        }.joined(separator: "\n")
    }

    /// The text of the visible rows, for tests and VoiceOver.
    var visibleText: String { accessibilityValue() as? String ?? "" }
}
