import AppKit
import CoreText
import VibeDiffCore

// MARK: What is said about the code: who uses a function, above it, and who wrote the line with the caret, behind it

extension CodeView {
    static let gapHeight: CGFloat = 20
    private static let hintFont = NSFont.systemFont(ofSize: 12)

    struct ClickedLine: Equatable {
        let key: LineKey
        /// The half of split mode it is in.
        let column: LineSide?
    }

    struct LineNote: Equatable {
        let text: String
        var commit: String?
        var toolTip = ""
    }

    // MARK: Where rows are, with the gaps above those that say how often they are used

    /// How many gaps are above the code of a row.
    private func gaps(upTo row: Double) -> Int {
        var low = 0, high = gapRows.count
        while low < high {
            let middle = (low + high) / 2
            if Double(gapRows[middle]) <= row { low = middle + 1 } else { high = middle }
        }
        return low
    }

    func gap(above row: Int) -> CGFloat {
        let count = gaps(upTo: Double(row))
        return count > 0 && gapRows[count - 1] == row ? gapSums[count] - gapSums[count - 1] : 0
    }

    /// The part of the gap where the usages are, right above the row; an open change is above that.
    func hintGap(above row: Int) -> CGFloat { gap(above: row) - rooms[row, default: 0] }

    /// Also for the end, `rows.count`.
    func top(ofRow row: Int) -> CGFloat { y(ofRow: Double(row)) }

    func y(ofRow position: Double) -> CGFloat {
        CGFloat(position) * lineHeight + gapSums[gaps(upTo: position)]
    }

    /// A gap belongs to the row below it.
    func position(atY y: CGFloat) -> Double {
        var low = 0, high = gapRows.count
        while low < high {
            let middle = (low + high) / 2
            if CGFloat(gapRows[middle]) * lineHeight + gapSums[middle] <= y { low = middle + 1 } else { high = middle }
        }
        let position = Double((y - gapSums[low]) / lineHeight)
        return low == 0 ? position : max(Double(gapRows[low - 1]), position)
    }

    func row(atY y: CGFloat) -> Int { Int(position(atY: y).rounded(.down)) }

    private var hintRows: [Int] {
        guard !usageHints.isEmpty else { return [] }
        let column: LineSide? = mode == .split ? .new : nil
        return rows.indices.filter { index in
            guard let (side, line) = rows[index].line(in: column), side == .new else { return false }
            return usageHints[line] != nil
        }
    }

    private var wantedRooms: [Int: CGFloat] {
        openMarks.reduce(into: [:]) { $0[$1.rows.upperBound, default: 0] += roomHeight(of: $1) }
    }

    func makeGaps() { makeGaps(hints: hintRows, rooms: wantedRooms) }

    private func makeGaps(hints: [Int], rooms: [Int: CGFloat]) {
        self.hints = hints
        self.rooms = rooms
        let withHint = Set(hints)
        gapRows = withHint.union(rooms.keys).sorted()
        gapSums = gapRows.reduce(into: [0]) { $0.append($0[$0.count - 1] + (withHint.contains($1) ? Self.gapHeight : 0) + rooms[$1, default: 0]) }
    }

    /// The text at the top stays where it is.
    func placeGaps() {
        redraw()
        let hints = hintRows, rooms = wantedRooms
        guard hints != self.hints || rooms != self.rooms else { return }
        let first = firstVisibleRow, offset = firstVisibleOffset, isAtStart = visibleRect.minY <= 0
        let caretRow = head.map(\.row).flatMap { isInView($0) ? $0 : nil }
        makeGaps(hints: hints, rooms: rooms)
        updateFrame()
        if !isAtStart { scrollToRow(first, offset: offset) }
        // A gap above it must not push it out of sight.
        if let caretRow, !isInView(caretRow) { scrollTo(y: top(ofRow: caretRow) + lineHeight - visibleRect.height) }
        if !sendButton.isHidden { placeSendButton() }
    }

    // MARK: Who wrote a line

    func askAuthor(of line: ClickedLine) {
        guard line != clickedLine || lineNote == nil else { return }
        (clickedLine, lineNote) = (line, nil)
        redraw()
        onClickLine?(line.key)
    }

    func showNote(_ note: LineNote?, for key: LineKey) {
        guard clickedLine?.key == key else { return }
        lineNote = note
    }

    func placeToolTip() {
        let area = lineNote?.toolTip.isEmpty == false ? shownNote()?.area : nil
        guard area != noteToolTip?.area || lineNote?.toolTip != noteToolTip.map({ $0.text as String }) else { return }
        if let noteToolTip { removeToolTip(noteToolTip.tag) }
        noteToolTip = nil
        guard let area, let toolTip = lineNote?.toolTip else { return }
        // The view does not keep the text.
        let owner = toolTip as NSString
        noteToolTip = (addToolTip(area, owner: owner, userData: nil), owner, area)
    }

    private func shownNote() -> (area: CGRect, icon: CGRect, text: CTLine)? {
        guard let clickedLine, let column = columns.first(where: { $0.side == clickedLine.column }) else { return nil }
        return visibleRowRange.lazy.compactMap { self.note($0, in: column) }.first
    }

    // MARK: Drawing

    private func make(_ text: String) -> (CTLine, width: CGFloat) {
        var attributes = textAttributes
        attributes[.font] = Self.hintFont
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        return (line, ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))))
    }

    /// In the gap above a row, where its text begins.
    func usageHint(_ row: Int, in column: CodeColumn) -> (area: CGRect, text: CTLine, line: Int)? {
        guard hintGap(above: row) > 0, let line = newLine(row, in: column), let hint = usageHints[line],
              let shown = displayLine(row, in: column.side), let text = diff?.line(of: rows[row], in: column.side) else { return nil }
        let top = top(ofRow: row) - Self.gapHeight
        let indent = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
        let (made, width) = make(hint)
        return (CGRect(x: area(of: indent..<indent, in: shown, top: top, column: column).minX, y: top, width: width, height: Self.gapHeight), made, line)
    }

    /// Behind the end of a row; `area` holds the icon too.
    func note(_ row: Int, in column: CodeColumn) -> (area: CGRect, icon: CGRect, text: CTLine)? {
        guard let lineNote, let clickedLine, clickedLine.column == column.side, let (side, line) = rows[row].line(in: column.side),
              clickedLine.key == LineKey(side: side, line: line), let shown = displayLine(row, in: column.side) else { return nil }
        let top = top(ofRow: row), x = max(column.textOrigin + shown.width, lineEnd(row, in: column)?.maxX ?? 0) + 4 * charWidth
        let (made, width) = make(lineNote.text)
        return (CGRect(x: x, y: top, width: 15 + width, height: lineHeight), CGRect(x: x, y: top + 4, width: 11, height: 11), made)
    }

    func drawHints(_ row: Int, column: CodeColumn, _ ctx: CGContext) {
        if let hint = usageHint(row, in: column) {
            ctx.setFillColor(resolved(Theme.gutterText))
            ctx.textPosition = CGPoint(x: hint.area.minX, y: hint.area.minY + 13)
            CTLineDraw(hint.text, ctx)
            widen(to: hint.area.maxX - column.textOrigin)
        }
        guard let note = note(row, in: column) else { return }
        ctx.setFillColor(resolved(Theme.gutterText))
        ctx.textPosition = CGPoint(x: note.icon.maxX + 4, y: baseline(forRowAt: note.area.minY) - 0.5)
        CTLineDraw(note.text, ctx)
        if let image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [Theme.gutterText]))) {
            let matrix = ctx.textMatrix, size = image.size
            image.draw(in: NSRect(x: note.icon.midX - size.width / 2, y: note.icon.midY - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            ctx.textMatrix = matrix
        }
        widen(to: note.area.maxX - column.textOrigin)
    }

    func usageSpot(_ row: Int, in column: CodeColumn, at point: NSPoint) -> Spot? {
        guard point.x >= column.textMinX, let hint = usageHint(row, in: column), hint.area.insetBy(dx: -4, dy: 0).contains(point) else { return nil }
        return .usages(line: hint.line, area: hint.area)
    }

    func noteSpot(_ row: Int, in column: CodeColumn, at point: NSPoint) -> Spot? {
        guard let commit = lineNote?.commit, point.x >= column.textMinX, point.x < column.maxX, note(row, in: column)?.area.contains(point) == true else { return nil }
        return .commit(commit)
    }
}
