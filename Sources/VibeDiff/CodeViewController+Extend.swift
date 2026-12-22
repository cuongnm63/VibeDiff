import AppKit
import VibeDiffCore

// MARK: A selection that grows with the code: a word, the expression, the statement, the function around it

extension CodeView {
    @objc func extendSelection(_ sender: Any?) { onExtendSelection?(true) }
    @objc func shrinkSelection(_ sender: Any?) { onExtendSelection?(false) }
}

/// One step of a selection that grew.
struct SelectionStep {
    let side: LineSide, before: Range<CodePoint>, after: Range<CodePoint>
}

extension CodeViewController {
    /// The selection, or the caret, in one version; nil when a line of only the other one is at its ends.
    private func selectedCode(_ side: LineSide) -> Range<CodePoint>? {
        guard let head = codeView.head else { return nil }
        let (from, to) = codeView.ordered ?? (head, head)
        func point(_ position: TextPosition) -> CodePoint? {
            guard codeView.rows.indices.contains(position.row) else { return nil }
            let row = codeView.rows[position.row]
            return (side == .old ? row.oldLine : row.newLine).map { CodePoint(line: $0, utf16Offset: position.utf16Offset) }
        }
        guard let start = point(from), let end = point(to) else { return nil }
        return start..<end
    }

    /// The version it grew in stays, though its ends may be in both by now.
    private var grown: (side: LineSide, range: Range<CodePoint>)? {
        if let last = selectionSteps.last, selectedCode(last.side) == last.after { return (last.side, last.after) }
        let sides: [LineSide] = codeView.selectionColumn.side.map { [$0] } ?? [.new, .old]
        return sides.lazy.compactMap { side in self.selectedCode(side).map { (side, $0) } }.first
    }

    func extendSelection() {
        guard let diff = codeView.diff else { return }
        // Without a caret it begins at the top of what is on screen.
        if codeView.head == nil { codeView.moveCaret(toRow: codeView.visibleRowRange.lowerBound) }
        guard let (side, selected) = grown else { return NSSound.beep() }
        if selectionSteps.last?.after != selected { selectionSteps = [] }
        let next = side == .old ? diff.old.extending(selected, syntax.oldTree) : diff.new.extending(selected, syntax.newTree)
        guard let next else { return NSSound.beep() }
        selectionSteps.append(SelectionStep(side: side, before: selected, after: next))
        select(next, side)
    }

    func shrinkSelection() {
        guard let last = selectionSteps.last, last.after == selectedCode(last.side) else { return NSSound.beep() }
        selectionSteps.removeLast()
        select(last.before, last.side)
    }

    private func select(_ range: Range<CodePoint>, _ side: LineSide) {
        func row(_ line: Int) -> Int? { codeView.rows.firstIndex { (side == .old ? $0.oldLine : $0.newLine) == line } }
        // What the selection reaches for may be in a fold or a closed block.
        for line in [range.lowerBound.line, range.upperBound.line] where row(line) == nil {
            unfold(line: side == .old ? newLine(forOld: line) : line)
        }
        guard let first = row(range.lowerBound.line), let last = row(range.upperBound.line) else { return NSSound.beep() }
        codeView.setSelection(from: TextPosition(row: first, utf16Offset: range.lowerBound.utf16Offset), to: TextPosition(row: last, utf16Offset: range.upperBound.utf16Offset))
        if codeView.hasSelection { codeView.placeSendButton() } else { codeView.hideSendButton() }
    }

    /// Of an unchanged line.
    private func newLine(forOld line: Int) -> Int {
        guard let before = codeView.diff?.hunks.last(where: { $0.old.upperBound <= line }) else { return line }
        return line - before.old.upperBound + before.new.upperBound
    }
}
