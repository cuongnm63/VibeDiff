import Foundation

/// A row of a list that matches what was typed, with the ranges to mark.
public struct FilterMatch: Equatable, Sendable {
    public let index: Int
    public let titleRanges: [NSRange]
    public let detailRanges: [NSRange]

    public init(index: Int, titleRanges: [NSRange], detailRanges: [NSRange]) {
        self.index = index
        self.titleRanges = titleRanges
        self.detailRanges = detailRanges
    }

    /// Every typed word must occur in the title or the detail. Rows with all words in the title come first; otherwise the order stays.
    public static func filter(_ rows: [(title: String, detail: String)], by text: String) -> [FilterMatch] {
        let words = plain(text).split(whereSeparator: \.isWhitespace).map(String.init)
        var inTitle: [FilterMatch] = [], others: [FilterMatch] = []
        for (index, row) in rows.enumerated() {
            let title = plain(row.title) as NSString, detail = plain(row.detail) as NSString
            var titleRanges: [NSRange] = [], detailRanges: [NSRange] = []
            var all = true
            for word in words {
                let range = find(word, in: title)
                if range.location != NSNotFound { titleRanges.append(range); continue }
                let other = find(word, in: detail)
                guard other.location != NSNotFound else { all = false; break }
                detailRanges.append(other)
            }
            guard all else { continue }
            let match = FilterMatch(index: index, titleRanges: titleRanges, detailRanges: detailRanges)
            if detailRanges.isEmpty { inTitle.append(match) } else { others.append(match) }
        }
        return inTitle + others
    }

    private static func find(_ word: String, in text: NSString) -> NSRange {
        text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
    }

    /// `đ` is a letter of its own, not a `d` with an accent. The replacement has the same length, so ranges still fit.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
    }
}
