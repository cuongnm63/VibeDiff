import AppKit
import CoreText
import VibeDiffCore

/// The matches to mark in the code.
struct FindHighlights {
    var found = FindResult()
    var current: FindMatch?
}

// MARK: Matches and the line opened from a search

extension CodeView {
    /// The row of `rows` that shows a line; nil when a fold hides it or the mode does not have it.
    func row(showing key: LineKey, in column: LineSide?) -> Int? {
        rows.firstIndex { row in
            guard let (side, line) = row.line(in: column) else { return false }
            return side == key.side && line == key.line
        }
    }

    /// A light band behind the line that a search result opened, with an edge that shows on every kind of row.
    func drawLineMark(top: CGFloat, column: CodeColumn, _ ctx: CGContext) {
        let width = column.maxX - column.textMinX
        ctx.setFillColor(resolved(Theme.markedLine))
        ctx.fill(CGRect(x: column.textMinX, y: top, width: width, height: lineHeight))
        ctx.setFillColor(resolved(Theme.matchEdge))
        ctx.fill([CGRect(x: column.textMinX, y: top, width: width, height: 1),
                  CGRect(x: column.textMinX, y: top + lineHeight - 1, width: width, height: 1)])
    }

    func drawHighlights(of key: LineKey, in line: DisplayLine, top: CGFloat, column: CodeColumn, _ ctx: CGContext) {
        let ranges = highlights.found.ranges(key.side, key.line)
        guard !ranges.isEmpty else { return }
        let current = highlights.current.flatMap { $0.side == key.side && $0.line == key.line && $0.column == column.side ? $0.range : nil }
        let shown = shownOffsets(of: line, in: column)
        var areas: [CGRect] = []
        for range in ranges where range.upperBound > shown.lowerBound && range != current {
            if range.lowerBound > shown.upperBound { break }
            areas.append(matchArea(range, in: line, top: top, column: column))
            // All matches past the cut of a long line share its "…".
            if range.upperBound > line.map.shownLength { break }
        }
        if !areas.isEmpty {
            // Two fills; stroking hundreds of rectangles would cost more than the text.
            ctx.setFillColor(resolved(Theme.matchEdge))
            ctx.fill(areas)
            ctx.setFillColor(resolved(Theme.match))
            ctx.fill(areas.map { $0.insetBy(dx: 1, dy: 1) })
        }
        if let current {
            let area = matchArea(current, in: line, top: top, column: column)
            ctx.setFillColor(resolved(Theme.currentMatchEdge))
            ctx.fill(area)
            ctx.setFillColor(resolved(Theme.currentMatch))
            ctx.fill(area.insetBy(dx: 2, dy: 2))
        }
    }

    private func matchArea(_ range: Range<Int>, in line: DisplayLine, top: CGFloat, column: CodeColumn) -> CGRect {
        let map = line.map
        guard range.upperBound > map.shownLength, map.shownLength < map.length else { return area(of: range, in: line, top: top, column: column) }
        let start = CTLineGetOffsetForStringIndex(line.line, min(map.displayOffset(range.lowerBound), map.displayLength - 1), nil)
        return CGRect(x: column.textOrigin + start, y: top, width: max(1, line.width - start), height: lineHeight)
    }

    /// The part of a line that can be on screen, so a long line with many matches costs no more than a short one.
    private func shownOffsets(of line: DisplayLine, in column: CodeColumn) -> ClosedRange<Int> {
        guard line.width > column.maxX - column.textMinX else { return 0...line.length }
        func offset(at x: CGFloat) -> Int {
            let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: x - column.textOrigin, y: 0))
            return index == kCFNotFound ? line.length : line.fileOffset(index)
        }
        let lower = offset(at: column.textMinX - charWidth)
        return lower...max(lower, offset(at: column.maxX + charWidth))
    }

    private func middle(_ row: Int) -> CGFloat { top(ofRow: row) + (lineHeight - visibleRect.height) / 2 }

    /// Puts a row in the middle.
    func center(_ row: Int) {
        scrollTo(x: 0, y: middle(row))
    }

    func isInView(_ row: Int) -> Bool { top(ofRow: row) >= visibleRect.minY + coveredHeight(above: row) && top(ofRow: row) + lineHeight <= visibleRect.maxY }

    /// Scrolls as little as needed to have a match fully in view, and to the middle when its row is not.
    func reveal(_ match: FindMatch) {
        guard let row = row(showing: LineKey(side: match.side, line: match.line), in: match.column) else { return }
        if !isInView(row) {
            scrollTo(y: middle(row))
        }
        guard let line = displayLine(row, in: match.column), let column = columns.first(where: { $0.side == match.column }) else { return }
        let area = matchArea(match.range, in: line, top: top(ofRow: row), column: column)
        let margin = 4 * charWidth
        guard area.minX < column.textMinX || area.maxX > column.maxX - margin else { return }
        let start = area.minX - column.textOrigin
        let room = column.maxX - column.textMinX
        scrollTo(x: start + area.width + margin <= room ? 0 : start - room / 3, y: visibleRect.minY)
    }
}
