import Foundation

/// The lines between commits, row by row. A line keeps its lane, so adding more commits never moves what is shown.
public struct CommitGraph: Sendable {
    public struct Row: Equatable, Sendable {
        /// Where the commit is.
        public let lane: Int
        /// Lanes whose line goes past the commit.
        public let passing: [Int]
        /// Lanes that come from above into the commit, and that leave it downwards.
        public let above, below: [Int]
        public var width: Int { ([lane] + passing + above + below).max()! + 1 }
    }

    /// The commit that each lane is on its way to.
    private var lanes: [String?] = []

    public init() {}

    public mutating func add(_ commit: String, parents: [String]) -> Row {
        let above = lanes.indices.filter { lanes[$0] == commit }
        let passing = lanes.indices.filter { lanes[$0] != nil && lanes[$0] != commit }
        let lane = above.first ?? free()
        for index in above { lanes[index] = nil }
        var below: [Int] = []
        for (index, parent) in parents.enumerated() {
            if let known = lanes.firstIndex(of: parent) {
                if !below.contains(known) { below.append(known) }
                continue
            }
            let next = index == 0 ? lane : free()
            lanes[next] = parent
            below.append(next)
        }
        while let last = lanes.last, last == nil { lanes.removeLast() }
        return Row(lane: lane, passing: passing, above: above, below: below)
    }

    private mutating func free() -> Int {
        if let index = lanes.firstIndex(where: { $0 == nil }) { return index }
        lanes.append(nil)
        return lanes.count - 1
    }
}
