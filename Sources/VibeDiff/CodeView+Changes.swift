import AppKit
import VibeDiffCore

// MARK: The marks of the whole file: a bar beside changed lines and a wedge where lines were removed

extension CodeView {
    struct ChangeMark: Equatable {
        enum Kind { case added, changed, removed }
        /// Which of the diff's hunks.
        let index: Int
        let kind: Kind
        /// Empty for removed lines: the boundary above that row.
        let rows: Range<Int>

        var color: NSColor {
            switch kind {
            case .added: Theme.addedBar
            case .changed: Theme.changedBar
            case .removed: Theme.removedMark
            }
        }
    }

    private static let barWidth: CGFloat = 4
    /// Where a click counts, beside the arrow of a block and without one.
    private static let reach: (narrow: CGFloat, wide: CGFloat) = (5, 14)

    /// The text of the file as it is, without rows for the changes; a deleted file has only the old text.
    static func marksChanges(_ mode: DiffMode, _ diff: FileDiff?) -> Bool { mode == .full && (diff?.new.count ?? 0) > 0 }
    var marksChanges: Bool { Self.marksChanges(mode, diff) }

    /// Without those that a collapsed block hides.
    static func changeMarks(of diff: FileDiff, in layout: CollapsedRows) -> [ChangeMark] {
        diff.hunks.enumerated().compactMap { index, hunk in
            let lower = layout.row(ofOrigin: hunk.new.lowerBound)
            if hunk.new.isEmpty { return layout.lines(hiding: hunk.new.lowerBound) == nil ? ChangeMark(index: index, kind: .removed, rows: lower..<lower) : nil }
            let upper = layout.row(ofOrigin: hunk.new.upperBound)
            return lower < upper ? ChangeMark(index: index, kind: hunk.old.isEmpty ? .added : .changed, rows: lower..<upper) : nil
        }
    }

    /// From top to bottom, in the gutter next to the text.
    func area(of mark: ChangeMark) -> CGRect {
        let x = (columns.last?.textMinX ?? gutterWidth) - Self.barWidth
        guard !mark.rows.isEmpty else {
            let row = mark.rows.lowerBound, end = top(ofRow: rows.count)
            let y = row < rows.count ? top(ofRow: row) - gap(above: row) : end
            return CGRect(x: x - 3, y: min(max(y, 6), max(6, end - 6)) - 6, width: 9, height: 12)
        }
        let y = top(ofRow: mark.rows.lowerBound)
        return CGRect(x: x, y: y, width: Self.barWidth, height: top(ofRow: mark.rows.upperBound - 1) + lineHeight - y)
    }

    func changeMark(at point: NSPoint) -> ChangeMark? {
        guard marksChanges, let column = columns.last, point.x < column.textMinX + 4, point.x >= column.textMinX - Self.reach.wide else { return nil }
        let row = row(atY: point.y), hasArrow = rows.indices.contains(row) && newLine(row, in: column).map { blocks[$0] != nil } == true
        guard !hasArrow || point.x >= column.textMinX - Self.reach.narrow else { return nil }
        // A wedge is small and lies on the bar of a neighbour, so it comes first.
        let near = changeMarks.filter { mark in
            let area = area(of: mark)
            return point.y >= area.minY && point.y < area.maxY
        }
        return near.first { $0.rows.isEmpty } ?? near.first
    }

    func drawChangeMarks(_ shown: ClosedRange<Int>, _ ctx: CGContext) {
        for mark in changeMarks where mark.rows.lowerBound <= shown.upperBound + 1 && mark.rows.upperBound >= shown.lowerBound {
            var area = area(of: mark)
            ctx.setFillColor(resolved(mark.color))
            if mark.rows.isEmpty {
                ctx.addLines(between: [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.midY), CGPoint(x: area.minX, y: area.maxY)])
                ctx.fillPath()
            } else {
                if mark.index == hoveredChange { area = CGRect(x: area.minX - 2, y: area.minY, width: area.width + 3, height: area.height) }
                ctx.fill(area)
            }
        }
    }
}

/// Where the changes of the whole file are, at the right edge of the code; a click goes to one.
final class ChangeRuler: NSView {
    static let width: CGFloat = 14
    /// The divider beside the code takes the clicks on the last points.
    private static let edge: CGFloat = 4, markWidth: CGFloat = 6
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private weak var code: CodeView?
    private var ticks: [(index: Int, area: NSRect, color: NSColor)] = []
    private var shown: (marks: [CodeView.ChangeMark], height: CGFloat, size: NSSize)?
    var onChoose: (Int) -> Void = { _ in }

    init(code: CodeView) {
        self.code = code
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Called with every scroll, which moves nothing here.
    func update() {
        guard let code else { return }
        let marks = code.changeMarks, height = code.top(ofRow: code.rows.count)
        if let shown, shown.marks == marks, shown.height == height, shown.size == bounds.size { return }
        shown = (marks, height, bounds.size)
        // A file that fits has its marks beside the lines.
        let scale = height > bounds.height && height > 0 ? bounds.height / height : 1
        ticks = marks.map { mark in
            let area = code.area(of: mark), tall = max(4, area.height * scale)
            return (mark.index, NSRect(x: bounds.width - Self.edge - Self.markWidth, y: min(area.minY * scale, bounds.height - tall), width: Self.markWidth, height: tall), mark.color)
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        update()
    }

    /// The nearest one: those of a long file stand close together.
    func tick(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        let near = ticks.map { (index: $0.index, distance: max($0.area.minY - point.y, point.y - $0.area.maxY, 0)) }.min { $0.distance < $1.distance }
        return near.flatMap { $0.distance <= 4 ? $0.index : nil }
    }

    func area(ofTick index: Int) -> NSRect? { ticks.first { $0.index == index }?.area }

    /// Everywhere else the scroller below it gets the click.
    override func hitTest(_ point: NSPoint) -> NSView? { tick(at: convert(point, from: superview)) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { if let index = tick(at: convert(event.locationInWindow, from: nil)) { onChoose(index) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow])
    }

    override func mouseMoved(with event: NSEvent) { point(at: tick(at: convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { point(at: nil) }

    private func point(at index: Int?) {
        if index != nil { NSCursor.pointingHand.set() } else if hovered != nil { NSCursor.arrow.set() }
        hovered = index
    }

    override func draw(_ dirtyRect: NSRect) {
        for tick in ticks {
            tick.color.setFill()
            (tick.index == hovered ? tick.area.insetBy(dx: -2, dy: -1) : tick.area).fill()
        }
    }
}
