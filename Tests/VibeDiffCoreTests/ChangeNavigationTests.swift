import Testing
@testable import VibeDiffCore

@Suite struct ChangeNavigationTests {
    private func context(_ line: Int) -> DiffRow { .context(old: line, new: line) }

    // 0 ctx, 1-2 removed + 3 added (one block), 4-5 ctx, 6 fold, 7 ctx, 8 added (block), 9 ctx
    private let rows: [DiffRow] = [
        .context(old: 0, new: 0), .removed(old: 1), .removed(old: 2), .added(new: 1),
        .context(old: 3, new: 2), .context(old: 4, new: 3), .fold(id: 4, count: 9), .context(old: 14, new: 13),
        .added(new: 14), .context(old: 15, new: 15),
    ]

    @Test func blockCoversRemovedRowsFollowedByAddedRows() {
        #expect(ChangeNavigation.block(in: rows, startingAt: 1) == 1..<4)
        #expect(ChangeNavigation.block(in: rows, startingAt: 8) == 8..<9)
    }

    @Test func visitedChangeThatIsStillVisibleDecidesTheNextStop() {
        #expect(ChangeNavigation.target(in: rows, visited: 1, visible: 0..<10, direction: .next) == 8)
        #expect(ChangeNavigation.target(in: rows, visited: 8, visible: 0..<10, direction: .previous) == 1)
        #expect(ChangeNavigation.target(in: rows, visited: 8, visible: 0..<10, direction: .next) == nil)
        #expect(ChangeNavigation.target(in: rows, visited: 1, visible: 0..<10, direction: .previous) == nil)
    }

    @Test func partlyVisibleVisitedBlockStillCounts() {
        #expect(ChangeNavigation.target(in: rows, visited: 1, visible: 3..<10, direction: .next) == 8)
    }

    @Test func scrolledAwayVisitedChangeIsForgottenAndTheTopRowDecides() {
        // The view shows rows 5...9 now; the first change at or below the top is the block at 8.
        #expect(ChangeNavigation.target(in: rows, visited: 1, visible: 5..<10, direction: .next) == 8)
        #expect(ChangeNavigation.target(in: rows, visited: 1, visible: 5..<10, direction: .previous) == 1)
    }

    @Test func visibleButUnvisitedBlockIsTheNextStop() {
        #expect(ChangeNavigation.target(in: rows, visited: nil, visible: 0..<10, direction: .next) == 1)
        #expect(ChangeNavigation.target(in: rows, visited: nil, visible: 8..<10, direction: .next) == 8)
        #expect(ChangeNavigation.target(in: rows, visited: nil, visible: 9..<10, direction: .next) == nil)
    }

    @Test func previousWithoutVisitedGoesToTheLastChangeAboveTheTop() {
        #expect(ChangeNavigation.target(in: rows, visited: nil, visible: 5..<10, direction: .previous) == 1)
        #expect(ChangeNavigation.target(in: rows, visited: nil, visible: 9..<10, direction: .previous) == 8)
        #expect(ChangeNavigation.target(in: rows, visited: nil, visible: 0..<10, direction: .previous) == nil)
    }

    @Test func visitedRowThatIsNotABlockStartIsIgnored() {
        #expect(ChangeNavigation.target(in: rows, visited: 2, visible: 0..<10, direction: .next) == 1)
    }

    @Test func blockThatIsComfortablyVisibleDoesNotScroll() {
        #expect(ChangeNavigation.scrollTop(forBlock: 20..<23, top: 10, visibleRows: 40) == nil)
    }

    @Test func blockNearAnEdgeOrOutsideScrollsToAQuarterFromTheTop() {
        #expect(ChangeNavigation.scrollTop(forBlock: 100..<103, top: 10, visibleRows: 40) == 90)
        #expect(ChangeNavigation.scrollTop(forBlock: 11..<12, top: 10, visibleRows: 40) == 1)
        #expect(ChangeNavigation.scrollTop(forBlock: 48..<49, top: 10, visibleRows: 40) == 38)
        #expect(ChangeNavigation.scrollTop(forBlock: 3..<4, top: 10, visibleRows: 40) == 0)
    }

    @Test func blockTallerThanTheViewShowsItsStart() {
        #expect(ChangeNavigation.scrollTop(forBlock: 20..<120, top: 10, visibleRows: 40) == 10)
        #expect(ChangeNavigation.scrollTop(forBlock: 30..<130, top: 10, visibleRows: 40) == 20)
    }

    @Test func arrivingInANewFileAlwaysPlacesTheBlock() {
        #expect(ChangeNavigation.scrollTop(forBlock: 20..<23, top: 10, visibleRows: 40, force: true) == 10)
    }

    @Test func fileBoundaryDecisions() {
        #expect(ChangeNavigation.fileStep(from: nil, count: 3, direction: .next) == 0)
        #expect(ChangeNavigation.fileStep(from: nil, count: 3, direction: .previous) == 2)
        #expect(ChangeNavigation.fileStep(from: 0, count: 3, direction: .next) == 1)
        #expect(ChangeNavigation.fileStep(from: 2, count: 3, direction: .next) == nil)
        #expect(ChangeNavigation.fileStep(from: 0, count: 3, direction: .previous) == nil)
        #expect(ChangeNavigation.fileStep(from: nil, count: 0, direction: .next) == nil)
    }

    // Full file: 0-2 ctx, 3 added (block), 4-5 ctx; lines deleted before row 0, before row 5 and after the last row.
    private let full: [DiffRow] = [
        .context(old: 1, new: 0), .context(old: 2, new: 1), .context(old: 3, new: 2), .added(new: 3),
        .context(old: 4, new: 4), .context(old: 8, new: 5),
    ]
    private let deletions = [0, 5, 6]

    @Test func deletionsAreStopsBetweenTheBlocks() {
        var forward: [Int] = []
        var position: Int?
        while let next = ChangeNavigation.target(in: full, deletions: deletions, visited: position, visible: 0..<6, direction: .next) {
            forward.append(next)
            position = next
        }
        #expect(forward == [0, 3, 5, 6])
        var backward: [Int] = []
        while let previous = ChangeNavigation.target(in: full, deletions: deletions, visited: position, visible: 0..<6, direction: .previous) {
            backward.append(previous)
            position = previous
        }
        #expect(backward == [5, 3, 0])
        #expect(FileDiff.previousChange(in: full, before: full.count + 1, deletions: deletions) == 6)
    }

    @Test func aDeletionIsAnEmptyBlock() {
        #expect(ChangeNavigation.block(in: full, startingAt: 5) == 5..<5)
        #expect(ChangeNavigation.block(in: full, startingAt: 6) == 6..<6)
        #expect(ChangeNavigation.block(in: full, startingAt: 3) == 3..<4)
    }

    @Test func visitedDeletionThatIsScrolledAwayIsForgotten() {
        #expect(ChangeNavigation.target(in: full, deletions: deletions, visited: 0, visible: 4..<6, direction: .previous) == 3)
        #expect(ChangeNavigation.target(in: full, deletions: deletions, visited: 6, visible: 0..<3, direction: .next) == 0)
    }

    @Test func pairedRowsFormOneBlock() {
        let split: [DiffRow] = [.context(old: 0, new: 0), .changed(old: 1, new: 1), .removed(old: 2), .context(old: 3, new: 2)]
        #expect(FileDiff.nextChange(in: split, after: -1) == 1)
        #expect(ChangeNavigation.block(in: split, startingAt: 1) == 1..<3)
    }
}
