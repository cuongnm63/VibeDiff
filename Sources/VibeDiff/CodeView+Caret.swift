import AppKit
import CoreText
import VibeDiffCore

/// The system's blinking caret. Clicks go through to the code.
final class CaretView: NSTextInsertionIndicator {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: The caret and the keys that move it

extension CodeView {
    private enum Move { case left, right, wordLeft, wordRight, lineStart, lineEnd, up, down, pageUp, pageDown, start, end }

    private static func move(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Move? {
        switch (keyCode, modifiers) {
        case (123, []): .left
        case (124, []): .right
        case (123, .option): .wordLeft
        case (124, .option): .wordRight
        case (123, .command): .lineStart
        case (124, .command): .lineEnd
        case (126, []): .up
        case (125, []): .down
        case (116, []): .pageUp
        case (121, []): .pageDown
        case (115, []), (126, .command): .start
        case (119, []), (125, .command): .end
        default: nil
        }
    }

    // MARK: Where it is

    /// nil when it is scrolled out of its column.
    var caretArea: CGRect? {
        guard let head, rows.indices.contains(head.row) else { return nil }
        let column = selectionColumn, top = top(ofRow: head.row)
        let x = displayLine(head.row, in: column.side).map { area(of: head.utf16Offset..<head.utf16Offset, in: $0, top: top, column: column).minX } ?? column.textOrigin
        guard x >= column.textMinX, x < column.maxX else { return nil }
        return CGRect(x: x - 1, y: top, width: 2, height: lineHeight)
    }

    func placeCaret() {
        guard isEmphasized, let area = caretArea else { caret.displayMode = .hidden; return }
        if caret.frame != area { caret.frame = area }
        caret.displayMode = .automatic
    }

    private func hasText(_ row: Int) -> Bool { rows.indices.contains(row) && rows[row].line(in: selectionColumn.side) != nil }

    /// Folds, and the empty places of split mode, have nothing to stand in.
    private func rowWithText(from row: Int, _ step: Int) -> Int? {
        sequence(first: row) { $0 + step }.prefix { rows.indices.contains($0) }.first(where: hasText)
    }

    private func nearestRow(_ row: Int) -> Int? {
        let row = min(max(0, row), rows.count - 1)
        return rowWithText(from: row, 1) ?? rowWithText(from: row, -1)
    }

    /// To the start of a row, or of the next one with text.
    func moveCaret(toRow row: Int) {
        if mode == .split, rows.indices.contains(row), !hasText(row), rows[row].isChange { selectionSide = selectionSide == .old ? .new : .old }
        guard let row = nearestRow(row) else { return }
        goalX = nil
        hideSendButton()
        let place = TextPosition(row: row, utf16Offset: 0)
        setSelection(from: place, to: place)
    }

    /// The line the caret is in, for finding it again in other rows.
    var caretLine: (key: LineKey, utf16Offset: Int)? {
        guard let head, rows.indices.contains(head.row), let (side, line) = rows[head.row].line(in: selectionColumn.side) else { return nil }
        return (LineKey(side: side, line: line), head.utf16Offset)
    }

    /// To a line, or the one above it that is left when something hides it.
    func putCaret(on key: LineKey, utf16Offset: Int) {
        let column = selectionColumn.side
        let row = rows.lastIndex { row in
            guard row.line(in: column) != nil, let line = key.side == .old ? row.oldLine : row.newLine else { return false }
            return line <= key.line
        }
        guard let row = row ?? nearestRow(0) else { return }
        let place = TextPosition(row: row, utf16Offset: min(utf16Offset, lineLength(row)))
        (anchor, head) = (place, place)
    }

    // MARK: Keys

    func moveCaret(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        guard let move = Self.move(event.keyCode, modifiers.subtracting(.shift)), !rows.isEmpty else { return false }
        guard let from = head, let start = nearestRow(from.row) else {
            moveCaret(toRow: visibleRowRange.lowerBound)
            revealCaret()
            return true
        }
        let extends = modifiers.contains(.shift)
        var to: TextPosition
        if !extends, let (first, last) = ordered, move == .left || move == .right {
            to = move == .left ? first : last
        } else {
            to = target(of: move, from: start == from.row ? from : TextPosition(row: start, utf16Offset: 0))
        }
        if !hasText(to.row) { to = from }
        if ![.up, .down, .pageUp, .pageDown].contains(move) { goalX = nil }
        setSelection(from: extends ? anchor ?? from : to, to: to)
        switch move {
        case .start: scrollTo(x: 0, y: 0)
        case .end: scrollTo(y: frame.height)
        default: revealCaret()
        }
        if hasSelection { placeSendButton() } else { caretStopped() }
        return true
    }

    /// Asks who wrote the line it is in.
    func caretStopped() {
        hideSendButton()
        guard let key = caretLine?.key else { return }
        askAuthor(of: ClickedLine(key: key, column: selectionColumn.side))
    }

    private func target(of move: Move, from: TextPosition) -> TextPosition {
        let text = diff?.line(of: rows[from.row], in: selectionColumn.side) ?? "", length = text.utf16.count
        let cut = displayLine(from.row, in: selectionColumn.side)?.map.shownLength ?? length
        func at(_ offset: Int) -> TextPosition { TextPosition(row: from.row, utf16Offset: offset) }
        switch move {
        case .left, .wordLeft:
            guard from.utf16Offset > 0 else { return rowWithText(from: from.row - 1, -1).map { TextPosition(row: $0, utf16Offset: lineLength($0)) } ?? from }
            // What a long line does not show is one step.
            if from.utf16Offset > cut { return at(cut) }
            return at(move == .left ? TextWords.previousCharacter(in: text, before: from.utf16Offset) : TextWords.previousWord(in: text, before: from.utf16Offset))
        case .right, .wordRight:
            guard from.utf16Offset < length else { return rowWithText(from: from.row + 1, 1).map { TextPosition(row: $0, utf16Offset: 0) } ?? from }
            let next = move == .right ? TextWords.nextCharacter(in: text, after: from.utf16Offset) : TextWords.nextWord(in: text, after: from.utf16Offset)
            return at(next > cut ? length : next)
        case .lineStart:
            let indent = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
            return at(from.utf16Offset == indent || indent == length ? 0 : indent)
        case .lineEnd: return at(length)
        case .up: return vertical(from, to: rowWithText(from: from.row - 1, -1)) ?? at(0)
        case .down: return vertical(from, to: rowWithText(from: from.row + 1, 1)) ?? at(length)
        case .pageUp, .pageDown:
            // Whole lines, so that the way back ends where it began.
            let page = max(1, (visibleRect.height / lineHeight).rounded(.down) - 2) * lineHeight * (move == .pageUp ? -1 : 1)
            let row = min(max(0, row(atY: max(0, top(ofRow: from.row) + lineHeight / 2 + page))), rows.count - 1)
            scrollBy(dy: page)
            return vertical(from, to: nearestRow(row)) ?? from
        case .start: return TextPosition(row: nearestRow(0) ?? from.row, utf16Offset: 0)
        case .end:
            let row = rowWithText(from: rows.count - 1, -1) ?? from.row
            return TextPosition(row: row, utf16Offset: lineLength(row))
        }
    }

    /// Below or above, at the column it came from, also after a shorter line.
    private func vertical(_ from: TextPosition, to row: Int?) -> TextPosition? {
        let column = selectionColumn
        guard let row, let line = displayLine(from.row, in: column.side), let other = displayLine(row, in: column.side) else { return nil }
        let x = goalX ?? area(of: from.utf16Offset..<from.utf16Offset, in: line, top: 0, column: column).minX - column.textOrigin
        goalX = x
        return TextPosition(row: row, utf16Offset: offset(atX: x, in: other))
    }

    /// Scrolls as little as needed.
    private func revealCaret() {
        guard let head else { return }
        let column = selectionColumn, visible = visibleRect, top = top(ofRow: head.row), above = top - hintGap(above: head.row)
        var y = visible.minY, x = visible.minX
        let cover = coveredHeight(above: head.row)
        if above < y + cover { y = max(0, above - cover) } else if top + lineHeight > visible.maxY { y = top + lineHeight - visible.height }
        if let line = displayLine(head.row, in: column.side) {
            let caretX = area(of: head.utf16Offset..<head.utf16Offset, in: line, top: top, column: column).minX, margin = 4 * charWidth
            if caretX < column.textMinX + 1 { x = max(0, x - (column.textMinX + margin - caretX)) } else if caretX > column.maxX - margin { x += caretX - (column.maxX - margin) }
            // Back to where lines begin, not almost.
            if caretX - column.textOrigin < column.maxX - column.textMinX - margin - Self.textInset { x = min(x, caretX < column.textMinX + 1 ? 0 : x) }
        }
        if x != visible.minX || y != visible.minY { scrollTo(x: x, y: y) }
    }
}
