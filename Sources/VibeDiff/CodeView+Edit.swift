import AppKit
import CoreText
import VibeDiffCore

// MARK: Typing. Places are UTF-8 offsets in the new version; the controller changes it and shows what came out.

extension CodeView {
    var isEditable: Bool { onEdit != nil && diff != nil }

    // MARK: Places

    /// nil in a removed line and in the old half.
    private func offset(of position: TextPosition, in rows: [DiffRow]) -> Int? {
        guard selectionColumn.side != .old, let diff, rows.indices.contains(position.row), let line = rows[position.row].newLine else { return nil }
        return diff.new.utf8Offset(line: line, utf16Offset: position.utf16Offset)
    }

    /// What typing replaces, with everything in a collapsed block that it goes over.
    var editedRange: Range<Int>? {
        if let (start, end) = wholeSelection {
            guard let from = offset(of: start, in: layout.all), let to = offset(of: end, in: layout.all), from <= to else { return nil }
            return from..<to
        }
        return head.flatMap { offset(of: $0, in: rows) }.map { $0..<$0 }
    }

    private func position(ofUTF8 offset: Int) -> TextPosition? {
        guard let diff, diff.new.count > 0 else { return nil }
        let place = diff.new.place(ofUTF8: offset)
        return row(showing: LineKey(side: .new, line: place.line), in: selectionColumn.side).map { TextPosition(row: $0, utf16Offset: place.utf16Offset) }
    }

    /// False when a fold or a collapsed block hides an end of it.
    func select(utf8 range: Range<Int>) -> Bool {
        if mode == .split { selectionSide = .new }
        guard let from = position(ofUTF8: range.lowerBound), let to = range.isEmpty ? from : position(ofUTF8: range.upperBound) else { return false }
        goalX = nil
        hideSendButton()
        setSelection(from: from, to: to)
        revealCaret()
        return true
    }

    // MARK: Changes

    private func change(_ range: Range<Int>?, to text: String, selecting selection: Range<Int>? = nil) {
        guard let range, let diff, let editedRange else { return NSSound.beep() }
        let end = range.lowerBound + text.utf8.count
        guard !range.isEmpty || !text.isEmpty else { return }
        let old = markedText == nil && !range.isEmpty && diff.new.string(inUTF8: range) == text
        if old { _ = select(utf8: selection ?? end..<end) } else { onEdit?(TextEdit(range: range, text: text), editedRange, selection ?? end..<end) }
    }

    private func text(_ range: Range<Int>) -> String { diff?.new.string(inUTF8: range) ?? "" }

    private func plain(_ string: String) -> String {
        let newline = diff?.new.newline ?? "\n"
        let text = string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return newline == "\n" ? text : text.replacingOccurrences(of: "\n", with: newline)
    }

    private func type(_ string: String, over range: Range<Int>?) {
        guard let range else { return NSSound.beep() }
        if ["}", ")", "]"].contains(string), range.isEmpty, let edit = closing(string, at: range.lowerBound) { return change(edit.range, to: edit.text) }
        change(range, to: plain(string))
    }

    /// A bracket that comes first in its line goes below the line that opened it.
    private func closing(_ bracket: String, at offset: Int) -> TextEdit? {
        guard let lines = diff?.new, lines.count > 0 else { return nil }
        let line = lines.place(ofUTF8: offset).line, start = lines.utf8Offset(line: line, utf16Offset: 0)
        guard offset > start, lines.string(inUTF8: start..<offset).allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        let close = Character(bracket), open: Character = close == "}" ? "{" : close == ")" ? "(" : "["
        var depth = 0
        for above in stride(from: line - 1, through: max(0, line - 2000), by: -1) {
            for character in lines[above].reversed() {
                if character == close { depth += 1 }
                guard character == open else { continue }
                if depth == 0 { return TextEdit(range: start..<offset, text: Self.indentation(of: lines[above]) + bracket) }
                depth -= 1
            }
        }
        return nil
    }

    private static func indentation(of line: Substring) -> String { String(line.prefix { $0 == " " || $0 == "\t" }) }

    private func insertLine() {
        guard let range = editedRange, let lines = diff?.new else { return NSSound.beep() }
        let place = lines.place(ofUTF8: range.lowerBound), content = lines.count > 0 ? lines[place.line] : ""
        let before = lines.string(inUTF8: lines.utf8Offset(line: place.line, utf16Offset: 0)..<range.lowerBound), newline = lines.newline
        let indent = String(Self.indentation(of: content).prefix(before.count))
        let end = lines.place(ofUTF8: range.upperBound), after = lines.count > 0 ? lines[end.line].utf16.dropFirst(end.utf16Offset).first.flatMap(UnicodeScalar.init) : nil
        let closers: [Character: UnicodeScalar] = ["{": "}", "(": ")", "[": "]"]
        var typed = newline + indent, rest = ""
        if let closer = before.last(where: { $0 != " " }).flatMap({ closers[$0] }) {
            typed += lines.indentation
            if after == closer { rest = newline + indent }
        }
        // `TextLines` does not count a line behind the last line break.
        if range.upperBound == lines.text.utf8.count, rest.isEmpty, typed == newline { rest = newline }
        let caret = range.lowerBound + typed.utf8.count
        change(range, to: typed + rest, selecting: caret..<caret)
    }

    private func delete(_ target: (_ line: Substring, _ utf16Offset: Int) -> Int, backward: Bool) {
        guard let range = editedRange, let lines = diff?.new else { return NSSound.beep() }
        guard range.isEmpty, lines.count > 0 else { return change(range, to: "") }
        let place = lines.place(ofUTF8: range.lowerBound), content = lines[place.line]
        let other: Int
        if backward {
            if place.utf16Offset == 0 {
                guard place.line > 0 else { return }
                other = lines.utf8Offset(line: place.line - 1, utf16Offset: .max)
            } else {
                other = lines.utf8Offset(line: place.line, utf16Offset: target(content, place.utf16Offset))
            }
        } else if place.utf16Offset >= content.utf16.count {
            // Up to where the next line begins, or over the line break at the very end.
            guard place.line + 1 < lines.count else { return }
            other = lines.utf8Offset(line: place.line + 1, utf16Offset: 0)
        } else {
            other = lines.utf8Offset(line: place.line, utf16Offset: target(content, place.utf16Offset))
        }
        change(min(other, range.lowerBound)..<max(other, range.lowerBound), to: "")
    }

    /// The lines of the selection. One that ends where a line begins does not mean that line.
    private var editedLines: ClosedRange<Int>? {
        guard let range = editedRange, let lines = diff?.new, lines.count > 0 else { return nil }
        let first = lines.place(ofUTF8: range.lowerBound).line, last = lines.place(ofUTF8: range.upperBound)
        return first...max(first, last.utf16Offset == 0 && !range.isEmpty ? last.line - 1 : last.line)
    }

    private func deleteLines() {
        guard let edited = editedLines, let lines = diff?.new else { return NSSound.beep() }
        let start = lines.utf8Offset(line: edited.lowerBound, utf16Offset: 0)
        if edited.upperBound + 1 < lines.count || edited.lowerBound == 0 { return change(start..<lines.utf8Offset(line: edited.upperBound + 1, utf16Offset: 0), to: "") }
        // The last ones: the caret goes to the line above.
        let end = lines.utf8Offset(line: edited.upperBound, utf16Offset: .max), above = lines.utf8Offset(line: edited.lowerBound - 1, utf16Offset: .max)
        change(above..<end, to: "")
    }

    private func indent(_ deeper: Bool) {
        guard let range = editedRange, let edited = editedLines, let lines = diff?.new else { return NSSound.beep() }
        let unit = lines.indentation
        if deeper, range.isEmpty || lines.place(ofUTF8: range.lowerBound).line == lines.place(ofUTF8: range.upperBound).line {
            guard unit != "\t" else { return change(range, to: unit) }
            let column = lines.place(ofUTF8: range.lowerBound).utf16Offset
            return change(range, to: String(repeating: " ", count: unit.count - column % unit.count))
        }
        // Line by line backwards would be as many steps to take back.
        let start = lines.utf8Offset(line: edited.lowerBound, utf16Offset: 0), end = lines.utf8Offset(line: edited.upperBound, utf16Offset: .max)
        var first = 0, all = 0
        let changed = edited.map { line -> String in
            let content = lines[line]
            let new = deeper ? (content.isEmpty ? "" : unit + content) : content.first == "\t" ? String(content.dropFirst())
                : String(content.dropFirst(min(unit == "\t" ? 4 : unit.count, content.prefix { $0 == " " }.count)))
            let growth = new.utf8.count - content.utf8.count
            if line == edited.lowerBound { first = growth }
            all += growth
            return new
        }
        guard all != 0 else { return }
        let from = max(start, range.lowerBound + first), to = range.isEmpty ? from : max(from, range.upperBound + (range.upperBound > end ? 0 : all))
        change(start..<end, to: changed.joined(separator: lines.newline), selecting: from..<min(to, end + all))
    }

    // MARK: Menu

    @objc func undo(_ sender: Any?) { onUndo?(true) }
    @objc func redo(_ sender: Any?) { onUndo?(false) }

    @objc func cut(_ sender: Any?) {
        guard let range = editedRange, let lines = diff?.new else { return NSSound.beep() }
        guard !hasSelection else {
            copy(sender)
            return change(range, to: "")
        }
        guard let line = editedLines?.lowerBound else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines[line] + "\n", forType: .string)
        cutLine = NSPasteboard.general.changeCount
        deleteLines()
    }

    /// Below themselves; a selection inside one line follows itself.
    @objc func duplicateLines(_ sender: Any?) {
        guard let range = editedRange, let edited = editedLines, let lines = diff?.new else { return NSSound.beep() }
        if !range.isEmpty, edited.count == 1 {
            let copy = lines.string(inUTF8: range)
            return change(range.upperBound..<range.upperBound, to: copy, selecting: range.upperBound..<(range.upperBound + range.count))
        }
        let start = lines.utf8Offset(line: edited.lowerBound, utf16Offset: 0), end = lines.utf8Offset(line: edited.upperBound, utf16Offset: .max)
        let copy = lines.newline + lines.string(inUTF8: start..<end), down = copy.utf8.count
        change(end..<end, to: copy, selecting: (range.lowerBound + down)..<(range.upperBound + down))
    }

    /// A caret goes on to the next line, so that the same key takes that one.
    @objc func toggleComment(_ sender: Any?) {
        guard let range = editedRange, let edited = editedLines, let lines = diff?.new else { return NSSound.beep() }
        let first = edited.first { lines[$0].contains { !$0.isWhitespace } } ?? edited.lowerBound
        guard let marks = commentMarks(first), let (edit, selection) = lines.togglingComments(edited, marks, selection: range) else { return NSSound.beep() }
        var after = selection
        if range.isEmpty, edited.upperBound + 1 < lines.count, lines[edited.lowerBound].contains(where: { !$0.isWhitespace }) {
            let new = lines.applying(edit), next = new.utf8Offset(line: edited.lowerBound + 1, utf16Offset: lines.place(ofUTF8: range.lowerBound).utf16Offset)
            after = next..<next
        }
        change(edit.range, to: edit.text, selecting: after)
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return NSSound.beep() }
        // A line that was cut as a whole goes above, wherever in the line the caret is.
        if !hasSelection, cutLine == NSPasteboard.general.changeCount, let line = editedLines?.lowerBound, let start = diff?.new.utf8Offset(line: line, utf16Offset: 0) {
            return change(start..<start, to: plain(text))
        }
        change(editedRange, to: plain(text))
    }

    // MARK: Keys

    /// False for what is not about the text.
    func typeKey(_ event: NSEvent) -> Bool {
        guard isEditable else { return false }
        if hasMarkedText() { return inputContext?.handleEvent(event) ?? false }
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if modifiers == .command, event.keyCode == 51 { deleteLines(); return true }
        if moveCaret(with: event) { return true }
        // Escape is for what is open above the code.
        if modifiers.contains(.command) || event.keyCode == 53 { return false }
        interpretKeyEvents([event])
        return true
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(deleteBackward(_:)), #selector(deleteBackwardByDecomposingPreviousCharacter(_:)): delete(TextWords.previousCharacter, backward: true)
        case #selector(deleteForward(_:)): delete(TextWords.nextCharacter, backward: false)
        case #selector(deleteWordBackward(_:)): delete(TextWords.previousWord, backward: true)
        case #selector(deleteWordForward(_:)): delete(TextWords.nextWord, backward: false)
        case #selector(deleteToBeginningOfLine(_:)), #selector(deleteToBeginningOfParagraph(_:)): delete({ _, _ in 0 }, backward: true)
        case #selector(deleteToEndOfLine(_:)), #selector(deleteToEndOfParagraph(_:)): delete({ line, _ in line.utf16.count }, backward: false)
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)): insertLine()
        case #selector(insertTab(_:)), #selector(insertTabIgnoringFieldEditor(_:)): indent(true)
        case #selector(insertBacktab(_:)): indent(false)
        default: break
        }
    }
}

// MARK: Input methods, which show letters before they are final

extension CodeView: @preconcurrency NSTextInputClient {
    private static let nowhere = NSRange(location: NSNotFound, length: 0)

    private func bytes(_ range: NSRange) -> Range<Int>? {
        guard range.location != NSNotFound, let lines = diff?.new else { return nil }
        let start = lines.utf8Offset(ofUTF16: range.location)
        return start..<max(start, lines.utf8Offset(ofUTF16: range.location + range.length))
    }

    private func units(_ range: Range<Int>?) -> NSRange {
        guard let range, let lines = diff?.new else { return Self.nowhere }
        let start = lines.utf16Offset(ofUTF8: range.lowerBound)
        return NSRange(location: start, length: lines.utf16Offset(ofUTF8: range.upperBound) - start)
    }

    private static func string(_ value: Any) -> String { (value as? NSAttributedString)?.string ?? value as? String ?? "" }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard isEditable else { return }
        let range = bytes(replacementRange) ?? markedText ?? editedRange, text = Self.string(string)
        let wasMarked = markedText != nil
        // Kept until here, so that the same letters are not taken for no change.
        if wasMarked || replacementRange.location != NSNotFound { change(range, to: plain(text)) } else { type(text, over: range) }
        markedText = nil
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard isEditable, let range = bytes(replacementRange) ?? markedText ?? editedRange else { return }
        let text = Self.string(string), units = text.utf16
        func length(_ offset: Int) -> Int { text.utf8.distance(from: text.startIndex, to: units.index(text.startIndex, offsetBy: min(max(0, offset), units.count))) }
        let start = range.lowerBound, from = start + (selectedRange.location == NSNotFound ? text.utf8.count : length(selectedRange.location))
        let to = selectedRange.location == NSNotFound ? from : start + length(selectedRange.location + selectedRange.length)
        change(range, to: text, selecting: from..<max(from, to))
        markedText = text.isEmpty ? nil : start..<(start + text.utf8.count)
    }

    func unmarkText() { markedText = nil }

    func dropMarkedText() {
        guard markedText != nil else { return }
        markedText = nil
        inputContext?.discardMarkedText()
    }

    func hasMarkedText() -> Bool { markedText != nil }
    func markedRange() -> NSRange { units(markedText) }
    func selectedRange() -> NSRange { units(editedRange) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let range = bytes(range), !range.isEmpty else { return nil }
        actualRange?.pointee = units(range)
        return NSAttributedString(string: text(range), attributes: [.font: Theme.codeFont()])
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let place = bytes(range).flatMap({ position(ofUTF8: $0.lowerBound) }), let line = displayLine(place.row, in: selectionColumn.side) else { return .zero }
        actualRange?.pointee = range
        let area = area(of: place.utf16Offset..<place.utf16Offset, in: line, top: top(ofRow: place.row), column: selectionColumn)
        return window.convertToScreen(convert(area, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        let position = position(at: convert(window.convertPoint(fromScreen: point), from: nil))
        return offset(of: position, in: rows).map { units($0..<$0).location } ?? NSNotFound
    }

    /// A line below letters that are not final yet.
    func drawMarkedText(_ ctx: CGContext) {
        guard let markedText, let start = position(ofUTF8: markedText.lowerBound), let end = position(ofUTF8: markedText.upperBound), start.row == end.row,
              let line = displayLine(start.row, in: selectionColumn.side) else { return }
        let area = area(of: start.utf16Offset..<end.utf16Offset, in: line, top: top(ofRow: start.row), column: selectionColumn)
        ctx.setFillColor(resolved(Theme.text))
        ctx.fill(CGRect(x: area.minX, y: area.maxY - 3, width: area.width, height: 1))
    }
}
