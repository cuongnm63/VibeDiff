import Foundation

/// How the commits of a pull request come into the other branch.
public enum MergeMethod: String, CaseIterable, Sendable {
    // The raw values are Bitbucket's names; `rebaseFastForward` is what GitHub calls rebase.
    case merge = "merge_commit", squash, rebaseFastForward = "rebase_fast_forward", rebaseMerge = "rebase_merge", fastForward = "fast_forward",
         squashFastForward = "squash_fast_forward"

    public var title: String {
        switch self {
        case .merge: "Merge"
        case .squash: "Squash and Merge"
        case .rebaseFastForward: "Rebase and Merge"
        case .rebaseMerge: "Rebase and Merge Commit"
        case .fastForward: "Fast-Forward"
        case .squashFastForward: "Squash and Fast-Forward"
        }
    }

    public func meaning(into branch: String) -> String {
        switch self {
        case .merge: "All its commits come into \(branch)."
        case .squash, .squashFastForward: "Its commits become one commit on \(branch)."
        case .rebaseFastForward: "Its commits are put on top of \(branch) one by one."
        case .rebaseMerge: "Its commits are put on top of \(branch), with a merge commit."
        case .fastForward: "\(branch) moves forward to its last commit."
        }
    }
}

/// What the repository allows, for someone who may merge.
public struct MergeOptions: Equatable, Sendable {
    /// The usual one first; never empty.
    public let methods: [MergeMethod]
    /// Why it cannot be merged now, in a few words.
    public let blocker: String?

    /// nil if nothing is allowed.
    init?(_ allowed: [MergeMethod], usual: MergeMethod?, blocker: String?) {
        guard !allowed.isEmpty else { return nil }
        let first = usual.flatMap { allowed.contains($0) ? $0 : nil } ?? allowed[0]
        methods = [first] + allowed.filter { $0 != first }
        self.blocker = blocker
    }
}
