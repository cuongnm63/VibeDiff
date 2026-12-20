import AppKit
import CoreText
import VibeDiffCore

/// A gutter with code next to it: the whole pane, or one half of it in split mode.
struct CodeColumn {
    /// nil for the only column, which shows both versions.
    let side: LineSide?
    /// The edges of the column and of its text; they stay put when the text scrolls sideways.
    let minX, textMinX, maxX: CGFloat
    /// Where the lines begin; it moves with the text.
    let textOrigin: CGFloat
}

// MARK: Layout and drawing of the three modes

extension CodeView {
    var columns: [CodeColumn] {
        let left = visibleRect.minX
        let width = viewportSize.width
        guard mode == .split else {
            return [CodeColumn(side: nil, minX: left, textMinX: left + gutterWidth, maxX: left + width, textOrigin: textOrigin)]
        }
        let half = (width / 2).rounded(.down)
        return [
            CodeColumn(side: .old, minX: left, textMinX: left + gutterWidth, maxX: left + half, textOrigin: textOrigin),
            CodeColumn(side: .new, minX: left + half, textMinX: left + half + gutterWidth, maxX: left + width, textOrigin: half + textOrigin),
        ]
    }

    var selectionColumn: CodeColumn {
        let columns = columns
        return columns.first { $0.side == selectionSide } ?? columns[0]
    }

    func column(at point: NSPoint) -> CodeColumn {
        let columns = columns
        return columns.last { point.x >= $0.minX } ?? columns[0]
    }

    func drawRows(_ shown: ClosedRange<Int>, in dirtyRect: NSRect, _ ctx: CGContext) {
        let emphasized = isEmphasized
        let columns = columns
        for column in columns { draw(column, rows: shown, emphasized: emphasized, ctx) }

        ctx.setFillColor(resolved(Theme.removedMark))
        for boundary in deletionMarks where boundary >= shown.lowerBound && boundary <= shown.upperBound + 1 {
            let y = min(max(0, top(ofRow: boundary) - 1), top(ofRow: rows.count) - 2)
            ctx.fill(CGRect(x: columns[0].minX, y: y, width: gutterWidth, height: 2))
        }
        if let markedChange { drawChangeBar(rows: markedChange, emphasized: emphasized, gutterX: columns[0].minX, dirtyRect, ctx) }

        ctx.setFillColor(resolved(Theme.separator))
        for column in columns {
            for x in [column.textMinX - 1, column.minX - 1] {
                ctx.fill(CGRect(x: x, y: dirtyRect.minY, width: 1, height: dirtyRect.height))
            }
        }
        for index in shown {
            if case .fold(_, let count) = rows[index] { drawFoldLabel(count: count, top: top(ofRow: index), from: columns[0], to: columns[columns.count - 1], ctx) }
        }
    }

    private func draw(_ column: CodeColumn, rows shown: ClosedRange<Int>, emphasized: Bool, _ ctx: CGContext) {
        let caretRow = emphasized && !hasSelection && (column.side == nil || column.side == selectionSide) ? head?.row : nil
        for index in shown {
            guard let color = background(of: rows[index], in: column) ?? (index == caretRow ? Theme.caretRow : nil) else { continue }
            if index == caretRow, background(of: rows[index], in: column) == nil {
                ctx.setFillColor(resolved(color))
                ctx.fill(CGRect(x: column.minX, y: top(ofRow: index), width: column.maxX - column.minX, height: lineHeight))
                continue
            }
            ctx.setFillColor(resolved(color))
            let gap = gap(above: index)
            ctx.fill(CGRect(x: column.minX, y: top(ofRow: index) - gap, width: column.maxX - column.minX, height: lineHeight + gap))
        }

        ctx.saveGState()
        let clipTop = top(ofRow: shown.lowerBound) - gap(above: shown.lowerBound)
        ctx.clip(to: CGRect(x: column.textMinX, y: clipTop, width: max(0, column.maxX - column.textMinX), height: top(ofRow: shown.upperBound) + lineHeight - clipTop))
        let holdsSelection = column.side == nil || column.side == selectionSide
        for index in shown {
            guard let line = displayLine(index, in: column.side) else { continue }
            let top = top(ofRow: index)
            let key = rows[index].line(in: column.side).map { LineKey(side: $0.side, line: $0.line) }
            if let key, drawsMarkedLine, key == markedLine { drawLineMark(top: top, column: column, ctx) }
            if rows[index].isChange, let key, let mark = inlineMark(key.side, key.line), !mark.isEmpty {
                ctx.setFillColor(resolved(key.side == .old ? Theme.removedInline : Theme.addedInline))
                ctx.fill(area(of: mark, in: line, top: top, column: column))
            }
            if holdsSelection, let (lower, upper) = selectionRange(inRow: index) {
                var area = area(of: lower..<max(lower, upper), in: line, top: top, column: column)
                if upper >= line.length, index != selectionEnd?.row { area.size.width += charWidth / 2 }
                ctx.setFillColor(resolved(emphasized ? Theme.selection : Theme.inactiveSelection))
                ctx.fill(area)
            }
            if let key { drawHighlights(of: key, in: line, top: top, column: column, ctx) }
            ctx.setFillColor(resolved(Theme.text))
            ctx.textPosition = CGPoint(x: column.textOrigin, y: baseline(forRowAt: top))
            CTLineDraw(line.line, ctx)
            if let hoveredLink, hoveredLink.row == index, hoveredLink.column == column.side { drawUnderline(hoveredLink, ctx) }
            drawLineEnd(index, column: column, ctx)
            drawHints(index, column: column, ctx)
        }
        ctx.restoreGState()

        for index in shown {
            drawGutter(rows[index], top: top(ofRow: index), column: column, ctx)
            drawArrow(index, column: column, ctx)
            drawComment(index, column: column, ctx)
        }
    }

    private func background(of row: DiffRow, in column: CodeColumn) -> NSColor? {
        switch row {
        case .context: return nil
        case .fold: return Theme.foldRow
        case .removed, .added, .changed:
            guard let (side, _) = row.line(in: column.side) else { return Theme.fillerRow }
            return side == .old ? Theme.removedRow : Theme.addedRow
        }
    }

    func area(of range: Range<Int>, in line: DisplayLine, top: CGFloat, column: CodeColumn) -> CGRect {
        func x(_ offset: Int) -> CGFloat {
            let shown = line.displayOffset(offset)
            return line.isUniform ? CGFloat(shown) * charWidth : CTLineGetOffsetForStringIndex(line.line, shown, nil)
        }
        let (start, end) = (x(range.lowerBound), x(range.upperBound))
        // Right-to-left text puts the end of the range left of its start.
        return CGRect(x: column.textOrigin + min(start, end), y: top, width: max(1, abs(end - start)), height: lineHeight)
    }

    /// The part of a changed line that differs from its pair; worked out when the line is first drawn.
    func inlineMark(_ side: LineSide, _ line: Int) -> Range<Int>? {
        let key = LineKey(side: side, line: line)
        if let known = markCache[key] { return known }
        guard let diff, let pair = diff.pair(of: line, on: side) else { return nil }
        let (old, new) = side == .old ? (line, pair) : (pair, line)
        guard old < diff.old.count, new < diff.new.count else { return nil }
        let changes = inlineChanges(old: diff.old[old], new: diff.new[new])
        markCache.updateValue(changes?.old, forKey: LineKey(side: .old, line: old))
        markCache.updateValue(changes?.new, forKey: LineKey(side: .new, line: new))
        return side == .old ? changes?.old : changes?.new
    }

    private func drawChangeBar(rows marked: Range<Int>, emphasized: Bool, gutterX: CGFloat, _ dirtyRect: NSRect, _ ctx: CGContext) {
        var top = top(ofRow: marked.lowerBound)
        var bottom = marked.isEmpty ? top : self.top(ofRow: marked.upperBound - 1) + lineHeight
        if marked.isEmpty {
            top = max(0, top - lineHeight / 2)
            bottom = min(self.top(ofRow: rows.count), bottom + lineHeight / 2)
        }
        let bar = CGRect(x: gutterX, y: top, width: 3, height: bottom - top).intersection(dirtyRect)
        guard !bar.isEmpty else { return }
        // Not cached: the accent color can change while the app runs.
        var color = Theme.changeBarInactive.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = (emphasized ? changeBarColor : Theme.changeBarInactive).cgColor
        }
        ctx.setFillColor(color)
        ctx.fill(bar)
    }

    private func drawGutter(_ row: DiffRow, top: CGFloat, column: CodeColumn, _ ctx: CGContext) {
        let numbers: [Int?] = switch mode {
        case .unified: [row.oldLine, row.newLine]
        case .split: [column.side == .old ? row.oldLine : row.newLine]
        case .full: [row.newLine ?? row.oldLine]
        }
        let y = baseline(forRowAt: top)
        var right = column.minX + commentSpace - 2
        for number in numbers {
            right += 12 + CGFloat(numberDigits) * charWidth
            guard let number else { continue }
            let digits = CGFloat(String(number + 1).count)
            ctx.setFillColor(resolved(Theme.gutterText))
            ctx.textPosition = CGPoint(x: right - digits * charWidth, y: y)
            CTLineDraw(numberLine(number + 1), ctx)
        }
        guard row.isChange, let (side, _) = row.line(in: column.side) else { return }
        ctx.setFillColor(resolved(side == .old ? Theme.removedMark : Theme.addedMark))
        ctx.textPosition = CGPoint(x: right + 12, y: y)
        CTLineDraw(side == .old ? minusLine : plusLine, ctx)
    }

    /// The right end of the numbers of the new version.
    func numberEnd(in column: CodeColumn) -> CGFloat {
        column.minX + commentSpace - 2 + (12 + CGFloat(numberDigits) * charWidth) * (mode == .unified ? 2 : 1)
    }

    private func drawFoldLabel(count: Int, top: CGFloat, from first: CodeColumn, to last: CodeColumn, _ ctx: CGContext) {
        let text = "\u{22EF} \(count) unchanged \(count == 1 ? "line" : "lines") \u{22EF}"
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: textAttributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let x = first.textMinX + max(12, (last.maxX - first.textMinX - width) / 2)
        // In split mode the label crosses the line between the halves.
        ctx.setFillColor(resolved(Theme.foldRow))
        ctx.fill(CGRect(x: x - 6, y: top, width: width + 12, height: lineHeight))
        ctx.setFillColor(resolved(Theme.gutterText))
        ctx.textPosition = CGPoint(x: x, y: baseline(forRowAt: top))
        CTLineDraw(line, ctx)
    }
}
