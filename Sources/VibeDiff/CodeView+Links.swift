import AppKit
import CoreText
import VibeDiffCore

// MARK: Command-click on a name or a path

extension CodeView {
    struct ShownLink: Equatable {
        let link: CodeLink
        let row: Int
        /// The half of split mode it is in.
        let column: LineSide?
        let area: CGRect
    }

    /// Command alone: with other keys a click means something else.
    static func followsLinks(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.contains(.command) && flags.isDisjoint(with: [.shift, .option, .control])
    }

    /// Removed lines have none: what they name may be gone.
    func link(at point: NSPoint) -> ShownLink? {
        let row = row(atY: point.y), column = column(at: point)
        guard let linkSource, point.y >= 0, rows.indices.contains(row), point.y >= top(ofRow: row), point.x >= column.textMinX, point.x < column.maxX,
              let (side, _) = rows[row].line(in: column.side), side == .new || !rows[row].isChange, let number = rows[row].newLine,
              let line = displayLine(row, in: column.side) else { return nil }
        let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x - column.textOrigin, y: 0))
        guard index != kCFNotFound else { return nil }
        let offset = line.fileOffset(index)
        // The position is the nearest gap between two letters; the pointer is on one of them.
        for offset in [offset, offset - 1] where offset >= 0 {
            guard let link = linkSource(number, offset) else { continue }
            let area = area(of: link.range, in: line, top: top(ofRow: row), column: column)
            if area.contains(point) { return ShownLink(link: link, row: row, column: column.side, area: area) }
        }
        return nil
    }

    func showLink(at point: NSPoint, _ flags: NSEvent.ModifierFlags) {
        guard Self.followsLinks(flags), visibleRect.contains(point) else { hoveredLink = nil; return }
        if let hoveredLink, hoveredLink.area.contains(point) { return }
        hoveredLink = link(at: point)
    }

    /// Command went down or up while the pointer stands still.
    func commandChanged(_ flags: NSEvent.ModifierFlags) {
        guard let window, window.isKeyWindow else { return }
        let before = hoveredLink
        showLink(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), flags)
        if hoveredLink != before, isPointerInside { (hoveredLink == nil ? NSCursor.iBeam : .pointingHand).set() }
    }

    func drawUnderline(_ shown: ShownLink, _ ctx: CGContext) {
        ctx.setFillColor(resolved(Theme.link))
        ctx.fill(CGRect(x: shown.area.minX, y: baseline(forRowAt: top(ofRow: shown.row)) + 2, width: shown.area.width, height: 1))
    }
}
