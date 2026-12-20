import AppKit
import VibeDiffCore

// MARK: Comments on the lines of a pull request, in a strip of their own at the left of the gutter

/// Which lines have comments. At the last line of each thread, as on GitHub.
struct LineComments: Equatable {
    /// Whether all of them are resolved.
    var lines: [CodeView.LineKey: Bool] = [:]
}

extension CodeView {
    struct CommentedRow: Equatable {
        let row: Int
        let column: LineSide?
    }

    /// GitHub and GitLab take comments only this near to a change.
    private static let reach = 3
    private static let buttonSize: CGFloat = 15

    var commentSpace: CGFloat { comments == nil ? 0 : 18 }

    /// Lines of the new version around the changes; those around two near changes are one range.
    var commentableRanges: [Range<Int>] {
        guard let diff else { return [] }
        var ranges: [Range<Int>] = []
        for hunk in diff.hunks {
            let range = max(0, hunk.new.lowerBound - Self.reach)..<min(diff.new.count, hunk.new.upperBound + Self.reach)
            if let last = ranges.last, range.lowerBound <= last.upperBound { ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound) } else { ranges.append(range) }
        }
        return ranges
    }

    private func canComment(_ key: LineKey) -> Bool {
        key.side == .new ? commentableRanges.contains { $0.contains(key.line) } : diff?.hunks.contains { $0.old.contains(key.line) } ?? false
    }

    /// What the services call the line: one that did not change belongs to the new version, in both halves.
    private func commentKey(_ row: Int, in column: CodeColumn) -> LineKey? {
        guard rows.indices.contains(row), let (side, line) = rows[row].line(in: column.side) else { return nil }
        if !rows[row].isChange, let new = rows[row].newLine { return LineKey(side: .new, line: new) }
        return LineKey(side: side, line: line)
    }

    /// Where a click opens the comments of a row, or the box for the first one.
    func commentSpot(_ row: Int, in column: CodeColumn) -> (key: LineKey, area: CGRect)? {
        guard let comments, let key = commentKey(row, in: column), comments.lines[key] != nil || canComment(key) else { return nil }
        return (key, CGRect(x: column.minX, y: top(ofRow: row), width: commentSpace + 2, height: lineHeight))
    }

    func showCommentButton(at point: NSPoint) {
        let row = row(atY: point.y), column = column(at: point)
        let isOn = comments != nil && point.y >= 0 && visibleRect.contains(point) && commentSpot(row, in: column) != nil
        commentedRow = isOn ? CommentedRow(row: row, column: column.side) : nil
    }

    func drawComment(_ row: Int, column: CodeColumn, _ ctx: CGContext) {
        let isPointed = commentedRow == CommentedRow(row: row, column: column.side)
        guard let comments, isPointed || !comments.lines.isEmpty, let key = commentKey(row, in: column), isPointed || comments.lines[key] != nil,
              let area = commentSpot(row, in: column)?.area else { return }
        let box = CGRect(x: area.minX + 3, y: area.midY - Self.buttonSize / 2, width: Self.buttonSize, height: Self.buttonSize)
        let matrix = ctx.textMatrix
        defer { ctx.textMatrix = matrix }
        if let isResolved = comments.lines[key] {
            let color = isResolved ? Theme.gutterText : Theme.commentMark
            guard let image = ReviewLook.symbol("text.bubble.fill", color, size: 11) else { return }
            image.draw(in: NSRect(x: box.midX - image.size.width / 2, y: box.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if isPointed {
            ctx.setFillColor(resolved(Theme.commentMark))
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(.white)
            ctx.setLineWidth(1.5)
            ctx.addLines(between: [CGPoint(x: box.midX - 3.5, y: box.midY), CGPoint(x: box.midX + 3.5, y: box.midY)])
            ctx.addLines(between: [CGPoint(x: box.midX, y: box.midY - 3.5), CGPoint(x: box.midX, y: box.midY + 3.5)])
            ctx.strokePath()
        }
    }

    /// The lines that a comment made at `key` is about: the selected ones if it is among them, all of them near the same change.
    func commentedLines(at key: LineKey) -> ClosedRange<Int> {
        let line = key.line + 1
        guard let code = selectedCode, code.isOld == (key.side == .old), code.lines.contains(line) else { return line...line }
        let ranges = key.side == .new ? commentableRanges : diff?.hunks.map(\.old) ?? []
        return ranges.contains { $0.contains(code.lines.lowerBound - 1) && $0.contains(code.lines.upperBound - 1) } ? code.lines : line...line
    }

    func place(of spot: CodeSpot, oldPath: String) -> CommentPlace? {
        guard let diff else { return nil }
        return CommentPlace(spot: spot, oldPath: oldPath, first: diff.codeLine(spot.lines.lowerBound - 1, isOld: spot.isOld), last: diff.codeLine(spot.lines.upperBound - 1, isOld: spot.isOld))
    }

    /// The last selected line, when it can be commented on.
    var selectionToComment: (key: LineKey, area: CGRect)? {
        guard comments != nil, let code = selectedCode else { return nil }
        let key = LineKey(side: code.isOld ? .old : .new, line: code.lines.upperBound - 1)
        guard canComment(key), let column = columns.first(where: { $0.side == selectionColumn.side }), let row = row(showing: key, in: column.side) else { return nil }
        return commentSpot(row, in: column)
    }
}
