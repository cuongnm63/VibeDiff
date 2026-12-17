import Foundation

/// The part that differs between two versions of a line, in UTF-16 units: what is left after the common start and end.
/// The ends never split a character. nil when there is nothing to mark, when the lines have too little in common for
/// a mark to say anything, or when one is too long.
public func inlineChanges(old: Substring, new: Substring) -> (old: Range<Int>, new: Range<Int>)? {
    guard isShortEnoughToMark(old), isShortEnoughToMark(new) else { return nil }
    let a = old.utf8
    let b = new.utf8

    var prefix = zip(a, b).prefix { $0 == $1 }.count
    // Equal bytes can end inside a character, e.g. before a skin tone or an accent.
    while !isBoundary(old, prefix) || !isBoundary(new, prefix) { prefix -= 1 }
    guard prefix < a.count || prefix < b.count else { return nil }

    let room = min(a.count, b.count) - prefix
    var suffix = zip(a.reversed(), b.reversed()).prefix(room).prefix { $0 == $1 }.count
    while !isBoundary(old, a.count - suffix) || !isBoundary(new, b.count - suffix) { suffix -= 1 }

    let oldRange = a.index(a.startIndex, offsetBy: prefix)..<a.index(a.endIndex, offsetBy: -suffix)
    let newRange = b.index(b.startIndex, offsetBy: prefix)..<b.index(b.endIndex, offsetBy: -suffix)
    let shared = textLength(old[..<oldRange.lowerBound]) + textLength(old[oldRange.upperBound...])
    let longer = max(shared + textLength(old[oldRange]), shared + textLength(new[newRange]))
    guard shared > 0, shared * 5 >= longer else { return nil }

    let start = old.utf16.distance(from: old.startIndex, to: oldRange.lowerBound)
    return (start..<(start + old[oldRange].utf16.count), start..<(start + new[newRange].utf16.count))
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
