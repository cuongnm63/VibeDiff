import Foundation

/// The part that differs between two versions of a line, in UTF-16 units: what is left after the common start and end,
/// aligned to words. The ends never split a character. nil when there is nothing to mark, when the lines have too
/// little in common for a mark to say anything, or when one is too long.
public func inlineChanges(old: Substring, new: Substring) -> (old: Range<Int>, new: Range<Int>)? {
    guard isShortEnoughToMark(old), isShortEnoughToMark(new), let parts = differingParts(old, new) else { return nil }
    let shared = textLength(old[..<parts.old.lowerBound]) + textLength(old[parts.old.upperBound...])
    let longer = shared + max(textLength(old[parts.old]), textLength(new[parts.new]))
    guard shared > 0, shared * 5 >= longer else { return nil }

    let aligned = alignedToWords(parts, old, new)
    let start = old.utf16.distance(from: old.startIndex, to: aligned.old.lowerBound)
    return (start..<(start + old[aligned.old].utf16.count), start..<(start + new[aligned.new].utf16.count))
}

typealias LineParts = (old: Range<String.Index>, new: Range<String.Index>)

/// What is left of two lines after their common start and end, cut between characters; nil when they are equal.
func differingParts(_ old: Substring, _ new: Substring) -> LineParts? {
    let a = old.utf8
    let b = new.utf8
    var prefix = zip(a, b).prefix { $0 == $1 }.count
    // Equal bytes can end inside a character, e.g. before a skin tone or an accent.
    while !isBoundary(old, prefix) || !isBoundary(new, prefix) { prefix -= 1 }
    guard prefix < a.count || prefix < b.count else { return nil }

    let room = min(a.count, b.count) - prefix
    var suffix = zip(a.reversed(), b.reversed()).prefix(room).prefix { $0 == $1 }.count
    while !isBoundary(old, a.count - suffix) || !isBoundary(new, b.count - suffix) { suffix -= 1 }
    return (a.index(a.startIndex, offsetBy: prefix)..<a.index(a.endIndex, offsetBy: -suffix),
            b.index(b.startIndex, offsetBy: prefix)..<b.index(b.endIndex, offsetBy: -suffix))
}

/// Edges inside a word make a mark hard to read. Where both lines have something to mark, such an edge moves out to the
/// end of the word. An insertion or deletion keeps its length and slides left, over text that repeats at its end, until
/// both edges are between words: `rim().t` becomes `trim().`. It stays where it is when there is no such place.
private func alignedToWords(_ parts: LineParts, _ old: Substring, _ new: Substring) -> LineParts {
    var (from, to) = (parts.old, parts.new)
    if !from.isEmpty, !to.isEmpty {
        while cutsWord(old, at: from.lowerBound) || cutsWord(new, at: to.lowerBound) {
            from = old.index(before: from.lowerBound)..<from.upperBound
            to = new.index(before: to.lowerBound)..<to.upperBound
        }
        while cutsWord(old, at: from.upperBound) || cutsWord(new, at: to.upperBound) {
            from = from.lowerBound..<old.index(after: from.upperBound)
            to = to.lowerBound..<new.index(after: to.upperBound)
        }
        return (from, to)
    }
    let line = from.isEmpty ? new : old
    var part: Range<String.Index> { from.isEmpty ? to : from }
    func back(_ text: Substring, _ range: Range<String.Index>) -> Range<String.Index> {
        text.index(before: range.lowerBound)..<text.index(before: range.upperBound)
    }
    while cutsWord(line, at: part.lowerBound) || cutsWord(line, at: part.upperBound) {
        guard part.lowerBound > line.startIndex else { return parts }
        let entering = line[line.index(before: part.lowerBound)]
        let leaving = line[line.index(before: part.upperBound)]
        guard entering.utf8.elementsEqual(leaving.utf8) else { return parts }
        (from, to) = (back(old, from), back(new, to))
    }
    return (from, to)
}

/// Whether a position is inside an identifier or a number, so a dot between digits does not end one.
private func cutsWord(_ line: Substring, at index: String.Index) -> Bool {
    guard index > line.startIndex, index < line.endIndex else { return false }
    func isInWord(_ index: String.Index) -> Bool {
        if TextWords.isWord(line[index]) { return true }
        guard line[index] == ".", index > line.startIndex, case let next = line.index(after: index), next < line.endIndex else { return false }
        return line[line.index(before: index)].isNumber && line[next].isNumber
    }
    return isInWord(index) && isInWord(line.index(before: index))
}

private func isShortEnoughToMark(_ line: Substring) -> Bool {
    let limit = SyntaxTree.maxLineLength
    // A UTF-16 unit takes at most three bytes, so a huge line is not decoded just to be refused.
    return line.utf8.count <= limit || (line.utf8.count <= limit * 3 && line.utf16.count <= limit)
}

private func isBoundary(_ line: Substring, _ offset: Int) -> Bool {
    String.Index(line.utf8.index(line.startIndex, offsetBy: offset), within: line) != nil
}

private func textLength(_ text: Substring) -> Int {
    text.unicodeScalars.reduce(0) { $0 + ($1.properties.isWhitespace ? 0 : 1) }
}
