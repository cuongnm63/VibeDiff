import AppKit
import VibeDiffCore

// MARK: A selection that grows with the code: a word, the expression, the statement, the function around it

extension CodeView {
    @objc func extendSelection(_ sender: Any?) { onExtendSelection?(true) }
    @objc func shrinkSelection(_ sender: Any?) { onExtendSelection?(false) }
}

extension CodeViewController {
    /// The selection, or the caret, in the new version; nil when a removed line is part of it.
    private var selectedCode: Range<CodePoint>? {
        guard let head = codeView.head else { return nil }
        let (from, to) = codeView.ordered ?? (head, head), column = codeView.selectionColumn.side
        func point(_ position: TextPosition) -> CodePoint? {
            guard codeView.rows.indices.contains(position.row), codeView.rows[position.row].line(in: column) != nil, let line = codeView.newLine(position.row, in: codeView.selectionColumn) else { return nil }
            return CodePoint(line: line, utf16Offset: position.utf16Offset)
        }
        guard let start = point(from), let end = point(to) else { return nil }
        return start..<end
    }

    func extendSelection() {
        guard let diff = codeView.diff else { return }
        // Without a caret it begins at the top of what is on screen.
        if codeView.head == nil { codeView.moveCaret(toRow: codeView.visibleRowRange.lowerBound) }
        guard let selected = selectedCode else { return NSSound.beep() }
        if selectionSteps.last?.after != selected { selectionSteps = [] }
        let word = selected.isEmpty ? diff.new.word(at: selected.lowerBound) : nil
        guard let next = word ?? (syntax.newTree.map { $0.enclosing(selected) } ?? diff.new.enclosing(selected)) else { return NSSound.beep() }
        selectionSteps.append((selected, next))
        select(next)
    }

    func shrinkSelection() {
        guard let last = selectionSteps.last, last.after == selectedCode else { return NSSound.beep() }
        selectionSteps.removeLast()
        select(last.before)
    }

    private func select(_ range: Range<CodePoint>) {
        let column = codeView.selectionColumn.side
        func row(_ line: Int) -> Int? { codeView.row(showing: .init(side: .new, line: line), in: column) }
        // What the selection reaches for may be in a fold or a closed block.
        for line in [range.lowerBound.line, range.upperBound.line] where row(line) == nil { unfold(line: line) }
        guard let first = row(range.lowerBound.line), let last = row(range.upperBound.line) else { return NSSound.beep() }
        codeView.setSelection(from: TextPosition(row: first, utf16Offset: range.lowerBound.utf16Offset), to: TextPosition(row: last, utf16Offset: range.upperBound.utf16Offset))
        if codeView.hasSelection { codeView.placeSendButton() } else { codeView.hideSendButton() }
    }
}
