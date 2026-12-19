import AppKit
import CoreText
import VibeDiffCore

// MARK: Collapsed blocks and the counts of usages, both after the end of a line

extension CodeView {
    private static let hintFont = NSFont.systemFont(ofSize: 11)
    /// The free strip of the gutter before the text.
    private static let arrowWidth: CGFloat = 16

    struct LineEnd {
        /// What a collapsed block shows, and the line it ends with.
        var chip: (area: CGRect, text: CTLine)?
        var tail: (x: CGFloat, text: CTLine)?
        var usages: (area: CGRect, text: CTLine)?
        var maxX: CGFloat = 0
    }

    enum Spot: Equatable { case block(header: Int), usages(line: Int, area: CGRect) }

    /// The line of the new version that a row shows in a column; the old half of split mode has neither arrows nor hints.
    private func newLine(_ row: Int, in column: CodeColumn) -> Int? {
        guard column.side != .old, let (side, line) = rows[row].line(in: column.side), side == .new else { return nil }
        return line
    }

    func lineEnd(_ row: Int, in column: CodeColumn) -> LineEnd? {
        guard let line = newLine(row, in: column) else { return nil }
        let block = layout.blocks[row], hint = usageHints[line]
        guard block != nil || hint != nil, let shown = displayLine(row, in: column.side) else { return nil }
        let top = CGFloat(row) * lineHeight
        var end = LineEnd()
        var x = column.textOrigin + shown.width
        func make(_ text: String, small: Bool) -> (CTLine, CGFloat) {
            var attributes = textAttributes
            if small { attributes[.font] = Self.hintFont }
            let made = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            return (made, ceil(CGFloat(CTLineGetTypographicBounds(made, nil, nil, nil))))
        }
        if let block, let diff {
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
        }
        if let hint {
            let (text, width) = make(hint, small: true)
            end.usages = (CGRect(x: x + 2 * charWidth, y: top, width: width, height: lineHeight), text)
            x += 2 * charWidth + width
        }
        end.maxX = x
        return end
    }

    func drawLineEnd(_ row: Int, column: CodeColumn, _ ctx: CGContext) {
        guard let end = lineEnd(row, in: column) else { return }
        let y = baseline(forRowAt: CGFloat(row) * lineHeight)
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
        if let (area, text) = end.usages {
            ctx.setFillColor(resolved(Theme.gutterText))
            ctx.textPosition = CGPoint(x: area.minX, y: y)
            CTLineDraw(text, ctx)
        }
        widen(to: end.maxX - column.textOrigin)
    }

    /// Down for an open block, to the right for a collapsed one.
    func drawArrow(_ row: Int, column: CodeColumn, _ ctx: CGContext) {
        guard let line = newLine(row, in: column), blocks[line] != nil else { return }
        let isCollapsed = layout.blocks[row] != nil
        let center = CGPoint(x: column.textMinX - 7.5, y: (CGFloat(row) + 0.5) * lineHeight)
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
        let row = Int(point.y / lineHeight), column = column(at: point)
        guard point.y >= 0, rows.indices.contains(row), let line = newLine(row, in: column) else { return nil }
        if point.x < column.textMinX {
            return point.x >= column.textMinX - Self.arrowWidth && blocks[line] != nil ? .block(header: line) : nil
        }
        guard point.x < column.maxX, let end = lineEnd(row, in: column) else { return nil }
        if end.chip?.area.contains(point) == true { return .block(header: line) }
        if let area = end.usages?.area, area.insetBy(dx: -4, dy: 0).contains(point) { return .usages(line: line, area: area) }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard sendButton.isHidden || !sendButton.frame.contains(point) else { return }
        (spot(at: point) == nil ? NSCursor.iBeam : .pointingHand).set()
    }
}
