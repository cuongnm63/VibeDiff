import Foundation

/// The decisions behind stepping through changes and files with the keyboard.
public enum ChangeNavigation {
    public enum Direction: Sendable { case next, previous }

    /// Rows that stay clear above and below a block that counts as comfortably visible.
    static let margin = 2.0

    /// The rows of the block that starts at `row`; empty when `row` is a deletion, the boundary above that row.
    public static func block(in rows: [DiffRow], startingAt row: Int) -> Range<Int> {
        guard rows.indices.contains(row), FileDiff.isChange(rows[row]) else { return row..<row }
        var end = row + 1
        while end < rows.count, FileDiff.isChange(rows[end]) { end += 1 }
        return row..<end
    }

    /// The first row of the block that contains `row`; nil when `row` is not a changed row.
    public static func blockStart(in rows: [DiffRow], containing row: Int) -> Int? {
        guard rows.indices.contains(row), FileDiff.isChange(rows[row]) else { return nil }
        var start = row
        while start > 0, FileDiff.isChange(rows[start - 1]) { start -= 1 }
        return start
    }

    /// The first row of the block to go to, or one of the `deletions`. `visited` is the one reached last; it only counts
    /// while part of it is in `visible`. Otherwise the top visible row is the position, so a block that is in view but
    /// not visited yet is the next stop.
    public static func target(in rows: [DiffRow], deletions: [Int] = [], visited: Int?, visible: Range<Int>, direction: Direction) -> Int? {
        let from: (next: Int, previous: Int)
        if let visited, isInView(visited, in: rows, deletions: deletions, visible: visible) {
            from = (visited, visited)
        } else {
            from = (visible.lowerBound - 1, visible.lowerBound)
        }
        switch direction {
        case .next: return FileDiff.nextChange(in: rows, after: from.next, deletions: deletions)
        case .previous: return FileDiff.previousChange(in: rows, before: from.previous, deletions: deletions)
        }
    }

    private static func isInView(_ start: Int, in rows: [DiffRow], deletions: [Int], visible: Range<Int>) -> Bool {
        if FileDiff.isBlockStart(rows, start) { return block(in: rows, startingAt: start).overlaps(visible) }
        guard deletions.contains(start) else { return false }
        return visible.contains(start) || (start == rows.count && visible.upperBound == start)
    }

    /// The row to put at the top so the block's first row is a quarter down; nil when the block is already
    /// comfortably in view and `force` is off. Rows may be fractions: a view scrolls by points.
    public static func scrollTop(forBlock block: Range<Int>, top: Double, visibleRows: Double, force: Bool = false) -> Double? {
        let margin = min(Self.margin, visibleRows / 8)
        if !force, Double(block.lowerBound) >= top + margin, Double(block.upperBound) <= top + visibleRows - margin { return nil }
        return max(0, Double(block.lowerBound) - visibleRows / 4)
    }

    /// The index of the file to open after `current` in the given direction; with no file selected, the first or the last.
    public static func fileStep(from current: Int?, count: Int, direction: Direction) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return direction == .next ? 0 : count - 1 }
        let target = direction == .next ? current + 1 : current - 1
        return (0..<count).contains(target) ? target : nil
    }
}
