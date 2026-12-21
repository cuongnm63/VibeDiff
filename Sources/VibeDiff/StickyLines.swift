import AppKit
import CoreText
import VibeDiffCore

// MARK: Which lines stay

extension CodeView {
    static let mostStickyLines = 5

    /// A first line of something around the code at the top, and where it stands below the upper edge.
    struct StickyLine: Equatable {
        let line: Int
        let y: CGFloat
    }

    private func newLine(atY y: CGFloat) -> Int? {
        let first = max(0, row(atY: y))
        // Removed lines and folds have none.
        return rows.indices.contains(first) ? rows[first..<min(rows.count, first + 200)].lazy.compactMap(\.newLine).first : nil
    }

    var stickyLines: [StickyLine] {
        let top = visibleRect.minY
        guard !scopes.isEmpty, !rows.isEmpty, top > 0 else { return [] }
        var found: [StickyLine] = []
        for scope in scopes where found.count < Self.mostStickyLines {
            let place = CGFloat(found.count) * lineHeight
            guard let line = newLine(atY: top + place), scope.line <= line, scope.lastLine >= line else { continue }
            guard self.top(ofRow: rows.firstIndex(coveringNewLine: scope.line)) < top + place else { continue }
            // Its last line pushes it out.
            let end = self.top(ofRow: rows.firstIndex(coveringNewLine: scope.lastLine)) + lineHeight - top
            found.append(StickyLine(line: scope.line, y: min(place, end - lineHeight)))
        }
        return found
    }

    /// What would lie over a row if it were at the top.
    func coveredHeight(above row: Int) -> CGFloat {
        guard !scopes.isEmpty, rows.indices.contains(row), let line = rows[row].newLine else { return 0 }
        return CGFloat(min(Self.mostStickyLines, scopes.count { $0.line < line && $0.lastLine >= line })) * lineHeight
    }
}

/// Lies over the code and draws these lines.
final class StickyLines: NSView {
    private let code: CodeView
    private(set) var lines: [CodeView.StickyLine] = []
    /// Only as high as needed: all of it is a picture in memory.
    private lazy var room = heightAnchor.constraint(equalToConstant: 0)
    /// Who wrote them.
    var authors: [Int: String] = [:] { didSet { if authors != oldValue { needsDisplay = true } } }
    var onChoose: (_ line: Int) -> Void = { _ in }
    /// Others than before.
    var onChange: ([Int]) -> Void = { _ in }

    init(code: CodeView) {
        self.code = code
        super.init(frame: .zero)
        room.isActive = true
        setAccessibilityElement(false)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func update() {
        let new = code.stickyLines
        // They also move sideways with the text.
        if !new.isEmpty || !lines.isEmpty { needsDisplay = true }
        let isOther = new.map(\.line) != lines.map(\.line)
        lines = new
        // Hidden, it needs no memory for a picture.
        if isHidden != new.isEmpty { isHidden = new.isEmpty }
        let wanted = CGFloat(new.count) * Theme.lineHeight + 1
        if room.constant != wanted { room.constant = wanted }
        if isOther { onChange(new.map(\.line)) }
    }

    private var height: CGFloat { lines.map(\.y).max().map { $0 + Theme.lineHeight } ?? 0 }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, convert(point, from: superview).y < height else { return nil }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) { code.enclosingScrollView?.scrollWheel(with: event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        if let hit = lines.first(where: { y >= $0.y && y < $0.y + Theme.lineHeight }) { onChoose(hit.line) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !lines.isEmpty, let ctx = NSGraphicsContext.current?.cgContext, let column = code.columns.last else { return }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        // One that is pushed out goes below those around it.
        for line in lines.reversed() { draw(line, column, ctx) }
        let shift = -code.visibleRect.minX
        ctx.setFillColor(code.resolved(Theme.separator))
        for column in code.columns { for x in [column.textMinX - 1, column.minX - 1] { ctx.fill(CGRect(x: x + shift, y: 0, width: 1, height: height)) } }
        ctx.fill(CGRect(x: 0, y: height, width: bounds.width, height: 1))
    }

    private func draw(_ sticky: CodeView.StickyLine, _ column: CodeColumn, _ ctx: CGContext) {
        let shift = -code.visibleRect.minX, y = code.baseline(forRowAt: sticky.y)
        ctx.setFillColor(code.resolved(Theme.background))
        ctx.fill(CGRect(x: 0, y: sticky.y, width: bounds.width, height: Theme.lineHeight))
        let number = code.numberLine(sticky.line + 1)
        ctx.setFillColor(code.resolved(Theme.gutterText))
        ctx.textPosition = CGPoint(x: code.numberEnd(in: column) + shift - CGFloat(CTLineGetTypographicBounds(number, nil, nil, nil)), y: y)
        CTLineDraw(number, ctx)
        guard let text = code.displayLine(ofNew: sticky.line) else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: column.textMinX + shift, y: sticky.y, width: max(0, column.maxX - column.textMinX), height: Theme.lineHeight))
        ctx.setFillColor(code.resolved(Theme.text))
        ctx.textPosition = CGPoint(x: column.textOrigin + shift, y: y)
        CTLineDraw(text.line, ctx)
        if let author = authors[sticky.line] {
            let x = column.textOrigin + shift + text.width + 3 * code.charWidth
            if let image = QuietButton.symbol("person", 10, Theme.gutterText, weight: .regular) {
                let matrix = ctx.textMatrix
                image.draw(in: NSRect(x: x, y: sticky.y + (Theme.lineHeight - image.size.height) / 2, width: image.size.width, height: image.size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                ctx.textMatrix = matrix
            }
            NSAttributedString(string: author, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Theme.gutterText]).draw(at: NSPoint(x: x + 15, y: sticky.y + 3))
        }
        ctx.restoreGState()
    }
}
