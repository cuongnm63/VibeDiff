import Foundation

/// The rows of a diff without those of collapsed blocks.
public struct CollapsedRows: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public let lines: Range<Int>
        public let hasChanges: Bool
        /// The hidden rows, as they are counted in `all`.
        let rows: Range<Int>
    }

    public let all: [DiffRow]
    public let rows: [DiffRow]
    /// By the row in `rows` of the line above them.
    public let blocks: [Int: Block]
    /// Where each of `rows` is in `all`; empty when nothing is hidden.
    private let origins: [Int]

    public init(_ all: [DiffRow], of diff: FileDiff, hiding ranges: [Range<Int>]) {
        self.all = all
        let wanted = Dictionary(ranges.map { ($0.lowerBound - 1, $0) }) { $0.count > $1.count ? $0 : $1 }
        var rows: [DiffRow] = [], origins: [Int] = [], blocks: [Int: Block] = [:]
        var index = 0
        while index < all.count, !wanted.isEmpty {
            rows.append(all[index])
            origins.append(index)
            let header = all[index].newLine.flatMap { wanted[$0] }
            index += 1
            guard let lines = header else { continue }
            var end = index
            search: for next in index..<all.count {
                switch all[next] {
                case .context(_, let new), .added(let new), .changed(_, let new):
                    if new >= lines.upperBound { break search }
                    end = next + 1
                case .fold(let id, let count):
                    if id + count > lines.upperBound { break search }
                    end = next + 1
                // Hidden when a line below it is.
                case .removed: break
                }
            }
            guard end > index else { continue }
            let hasChanges = diff.hunks.contains { $0.new.isEmpty ? lines.contains($0.new.lowerBound) : $0.new.overlaps(lines) }
            blocks[rows.count - 1] = Block(lines: lines, hasChanges: hasChanges, rows: index..<end)
            index = end
        }
        self.rows = blocks.isEmpty ? all : rows
        self.origins = blocks.isEmpty ? [] : origins
        self.blocks = blocks
    }

    /// Where a row, or the boundary above it, is in `all`.
    public func origin(of row: Int) -> Int {
        origins.isEmpty ? row : row < origins.count ? origins[row] : all.count
    }

    /// The first row that shows or follows what is at `origin` in `all`.
    public func row(ofOrigin origin: Int) -> Int {
        if origins.isEmpty { return origin }
        var low = 0, high = origins.count
        while low < high {
            let middle = (low + high) / 2
            if origins[middle] < origin { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The lines that hide a row of `all`, or the boundary above it.
    public func lines(hiding origin: Int) -> Range<Int>? { blocks.values.first { $0.rows.contains(origin) }?.lines }
}
