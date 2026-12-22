import AppKit
import CoreText
import VibeDiffCore

// MARK: Collapsed blocks

extension CodeView {
    private static let hintFont = NSFont.systemFont(ofSize: 12)
    /// The free strip of the gutter before the text.
    private static let arrowWidth: CGFloat = 16

    struct LineEnd {
        /// What a collapsed block shows, and the line it ends with.
        var chip: (area: CGRect, text: CTLine)?
        var tail: (x: CGFloat, text: CTLine)?
        var maxX: CGFloat = 0
    }

    enum Spot: Equatable { case block(header: Int), usages(line: Int, area: CGRect), commit(String), comment(LineKey, area: CGRect), change(Int) }

    /// The line of the new version that a row shows in a column; the old half of split mode has no arrows.
    func newLine(_ row: Int, in column: CodeColumn) -> Int? {
        guard column.side != .old, let (side, line) = rows[row].line(in: column.side), side == .new else { return nil }
        return line
    }

    func lineEnd(_ row: Int, in column: CodeColumn) -> LineEnd? {
        guard newLine(row, in: column) != nil, let block = layout.blocks[row], let diff, let shown = displayLine(row, in: column.side) else { return nil }
        let top = top(ofRow: row)
        var end = LineEnd()
        var x = column.textOrigin + shown.width
        func make(_ text: String, small: Bool) -> (CTLine, CGFloat) {
            var attributes = textAttributes
            if small { attributes[.font] = Self.hintFont }
            let made = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            return (made, ceil(CGFloat(CTLineGetTypographicBounds(made, nil, nil, nil))))
        }
        let count = block.lines.count
        let (text, width) = make("\u{22EF} \(count) \(count == 1 ? "line" : "lines")\(block.hasChanges ? ", changed" : "")", small: true)
        let area = CGRect(x: x + charWidth, y: top + 2, width: width + 10, height: lineHeight - 4)
        end.chip = (area, text)
        x = area.maxX
        let last = diff.new[block.lines.upperBound - 1].drop { $0.isWhitespace }
        if !last.isEmpty, last.count <= 40 {
            let (text, width) = make(String(last), small: false)
            end.tail = (x + charWidth / 2, text)
            x += charWidth / 2 + width
        }
        end.maxX = x
        return end
    }

    func drawLineEnd(_ row: Int, column: CodeColumn, _ ctx: CGContext) {
        guard let end = lineEnd(row, in: column) else { return }
        let y = baseline(forRowAt: top(ofRow: row))
        if let (area, text) = end.chip {
            ctx.setFillColor(resolved(Theme.collapsed))
            ctx.addPath(CGPath(roundedRect: area, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(resolved(layout.blocks[row]?.hasChanges == true ? Theme.addedMark : Theme.gutterText))
            ctx.textPosition = CGPoint(x: area.minX + 5, y: y - 0.5)
            CTLineDraw(text, ctx)
        }
        if let (x, text) = end.tail {
            ctx.setFillColor(resolved(Theme.text))
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(text, ctx)
        }
        widen(to: end.maxX - column.textOrigin)
    }

    /// Down for an open block, to the right for a collapsed one.
    func drawArrow(_ row: Int, column: CodeColumn, _ ctx: CGContext) {
        guard let line = newLine(row, in: column), blocks[line] != nil else { return }
        let isCollapsed = layout.blocks[row] != nil
        let center = CGPoint(x: column.textMinX - 7.5, y: top(ofRow: row) + lineHeight / 2)
        let (long, short): (CGFloat, CGFloat) = (3.5, 1.75)
        let points = isCollapsed
            ? [CGPoint(x: -short, y: -long), CGPoint(x: short, y: 0), CGPoint(x: -short, y: long)]
            : [CGPoint(x: -long, y: -short), CGPoint(x: 0, y: short), CGPoint(x: long, y: -short)]
        ctx.setStrokeColor(resolved(isCollapsed ? Theme.text : Theme.gutterText))
        ctx.setLineWidth(1.25)
        ctx.addLines(between: points.map { CGPoint(x: center.x + $0.x, y: center.y + $0.y) })
        ctx.strokePath()
    }

    /// What a click at a point does, other than select.
    func spot(at point: NSPoint) -> Spot? {
        let row = row(atY: point.y), column = column(at: point)
        guard point.y >= 0, rows.indices.contains(row) else { return nil }
        if let mark = changeMark(at: point) { return .change(mark.index) }
        if point.y < top(ofRow: row) { return usageSpot(row, in: column, at: point) }
        if let note = noteSpot(row, in: column, at: point) { return note }
        if let comment = commentSpot(row, in: column), comment.area.contains(point) { return .comment(comment.key, area: comment.area) }
        let end = point.x >= column.textMinX && point.x < column.maxX ? lineEnd(row, in: column) : nil
        guard let line = newLine(row, in: column) else { return nil }
        if point.x < column.textMinX {
            return point.x >= column.textMinX - Self.arrowWidth && blocks[line] != nil ? .block(header: line) : nil
        }
        return end?.chip?.area.contains(point) == true ? .block(header: line) : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow])
    }

    override func mouseMoved(with event: NSEvent) {
        // A tracking area knows nothing of what lies over the view, such as a panel.
        guard isOnTop(at: event.locationInWindow) else { return pointerLeft() }
        isPointerInside = true
        let point = convert(event.locationInWindow, from: nil)
        guard sendButton.isHidden || !sendButton.frame.contains(point) else { return }
        showLink(at: point, event.modifierFlags)
        showCommentButton(at: point)
        hoveredChange = changeMark(at: point)?.index
        (spot(at: point) == nil && hoveredLink == nil ? NSCursor.iBeam : .pointingHand).set()
    }

    override func mouseExited(with event: NSEvent) { pointerLeft() }

    private func isOnTop(at location: NSPoint) -> Bool {
        guard let content = window?.contentView, let parent = content.superview else { return true }
        guard let hit = content.hitTest(parent.convert(location, from: nil)), hit.isDescendant(of: self) else { return false }
        return !subviews.contains { $0 is OpenChange && hit.isDescendant(of: $0) }
    }

    /// The cursor was set by hand, so it has to be put back by hand.
    private func pointerLeft() {
        hoveredLink = nil
        hoveredChange = nil
        commentedRow = nil
        guard isPointerInside else { return }
        isPointerInside = false
        NSCursor.arrow.set()
    }
}
