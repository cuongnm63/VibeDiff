import AppKit
import CoreText
import VibeDiffCore

// MARK: What is said above the line that was clicked: who uses it, and who wrote it

extension CodeView {
    static let inlayHeight: CGFloat = 18
    private static let inlayFont = NSFont.systemFont(ofSize: 11)

    struct ClickedLine: Equatable {
        let key: LineKey
        /// The half of split mode it was clicked in.
        let column: LineSide?
    }

    struct LineNote: Equatable {
        let text: String
        var commit: String?
        var toolTip = ""
    }

    struct Inlay {
        var usages: (area: CGRect, text: CTLine, line: Int)?
        var icon: CGRect?
        var note: (area: CGRect, text: CTLine)?
    }

    // MARK: Where rows are, with the gap that it opens

    /// Also for the end, `rows.count`.
    func top(ofRow row: Int) -> CGFloat { y(ofRow: Double(row)) }

    func y(ofRow position: Double) -> CGFloat {
        CGFloat(position) * lineHeight + (inlayRow.map { position >= Double($0) } == true ? Self.inlayHeight : 0)
    }

    /// The gap belongs to the row below it.
    func position(atY y: CGFloat) -> Double {
        guard let inlayRow, y >= CGFloat(inlayRow) * lineHeight else { return Double(y / lineHeight) }
        return max(Double(inlayRow), Double((y - Self.inlayHeight) / lineHeight))
    }

    func row(atY y: CGFloat) -> Int { Int(position(atY: y).rounded(.down)) }

    // MARK: Opening it

    private func usageHint(_ key: LineKey) -> String? { key.side == .new ? usageHints[key.line] : nil }

    /// The count of usages is known already. Where there is none, the last line keeps its gap until it is known who wrote this one.
    func clicked(_ line: ClickedLine) {
        guard line != lastClicked || lineNote == nil else { return }
        lastClicked = line
        if usageHint(line.key) != nil { show(line, nil) }
        onClickLine?(line.key)
    }

    func showNote(_ note: LineNote?, for key: LineKey) {
        if let lastClicked, lastClicked.key == key { show(lastClicked, note) }
    }

    func closeInlay() { show(nil, nil) }

    private func show(_ line: ClickedLine?, _ note: LineNote?) {
        if line == nil { lastClicked = nil }
        clickedLine = line
        lineNote = note
        placeInlay()
    }

    var wantedInlayRow: Int? {
        guard let clickedLine, lineNote != nil || usageHint(clickedLine.key) != nil else { return nil }
        return row(showing: clickedLine.key, in: clickedLine.column)
    }

    /// The line that was clicked stays under the pointer; what is above it moves.
    func placeInlay() {
        defer { placeToolTip() }
        let row = wantedInlayRow
        setNeedsDisplay(visibleRect)
        guard row != inlayRow, let fixed = row ?? inlayRow else { return }
        let before = top(ofRow: fixed), visibleTop = visibleRect.minY
        inlayRow = row
        updateFrame()
        var y = visibleTop + top(ofRow: fixed) - before
        if row != nil { y = min(y, top(ofRow: fixed) - Self.inlayHeight) }
        scrollTo(y: y)
        if !sendButton.isHidden { placeSendButton() }
    }

    private func placeToolTip() {
        if let noteToolTip { removeToolTip(noteToolTip.tag) }
        noteToolTip = nil
        guard let text = lineNote?.toolTip, !text.isEmpty, let column = columns.first(where: { $0.side == clickedLine?.column }), let area = inlay(in: column)?.note?.area else { return }
        // The view does not keep the text.
        let owner = text as NSString
        noteToolTip = (addToolTip(area, owner: owner, userData: nil), owner)
    }

    // MARK: Drawing

    func inlay(in column: CodeColumn) -> Inlay? {
        guard let inlayRow, let clickedLine, clickedLine.column == column.side, let shown = displayLine(inlayRow, in: column.side),
              let text = diff?.line(of: rows[inlayRow], in: column.side) else { return nil }
        let top = top(ofRow: inlayRow) - Self.inlayHeight
        let indent = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
        var x = area(of: indent..<indent, in: shown, top: top, column: column).minX
        var inlay = Inlay()
        func make(_ text: String) -> (CGRect, CTLine) {
            var attributes = textAttributes
            attributes[.font] = Self.inlayFont
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let area = CGRect(x: x, y: top, width: ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))), height: Self.inlayHeight)
            return (area, line)
        }
        if let hint = usageHint(clickedLine.key) {
            let (area, text) = make(hint)
            inlay.usages = (area, text, clickedLine.key.line)
            x = area.maxX + 14
        }
        if let lineNote {
            inlay.icon = CGRect(x: x, y: top + 4, width: 11, height: 11)
            x += 15
            inlay.note = make(lineNote.text)
        }
        return inlay
    }

    func drawInlay(in column: CodeColumn, _ ctx: CGContext) {
        guard let inlay = inlay(in: column) else { return }
        ctx.setFillColor(resolved(Theme.gutterText))
        var end = column.textOrigin
        for case let (area, text)? in [inlay.usages.map { ($0.area, $0.text) }, inlay.note] {
            ctx.textPosition = CGPoint(x: area.minX, y: area.minY + 13)
            CTLineDraw(text, ctx)
            end = area.maxX
        }
        if let icon = inlay.icon, let image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [Theme.gutterText]))) {
            let matrix = ctx.textMatrix
            let size = image.size
            image.draw(in: NSRect(x: icon.midX - size.width / 2, y: icon.midY - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            ctx.textMatrix = matrix
        }
        widen(to: end - column.textOrigin)
    }

    func inlaySpot(at point: NSPoint) -> Spot? {
        guard let inlay = inlay(in: column(at: point)) else { return nil }
        if let (area, _, line) = inlay.usages, area.insetBy(dx: -4, dy: 0).contains(point) { return .usages(line: line, area: area) }
        if let commit = lineNote?.commit, let icon = inlay.icon, let note = inlay.note, icon.union(note.area).insetBy(dx: -2, dy: 0).contains(point) { return .commit(commit) }
        return nil
    }
}
