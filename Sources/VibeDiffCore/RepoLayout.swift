import Foundation

public struct RepoLayout: Equatable, Sendable {
    public let root: URL
    public let gitDirectory: URL
    public let commonDirectory: URL

    public init(root: URL, gitDirectory: URL, commonDirectory: URL) {
        self.root = root
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory
    }

    /// Whether a change at this absolute path can alter the changed file list.
    public func isRelevant(_ path: String) -> Bool {
        // No standardizedFileURL: it strips the /private prefix that FSEvents reports.
        let components = URL(fileURLWithPath: path).pathComponents

        // `HEAD` and `index` are per worktree; refs are shared through the common directory.
        if let rest = Self.remainder(of: components, below: gitDirectory) {
            // The last three tell that a merge or rebase goes on.
            if rest.count == 1, ["HEAD", "index", "MERGE_HEAD", "rebase-merge", "rebase-apply"].contains(rest[0]) { return true }
        }
        if let rest = Self.remainder(of: components, below: commonDirectory) {
            if rest == ["packed-refs"] { return true }
            if rest.first == "refs" { return !rest.contains { $0.hasSuffix(".lock") } }
        }
        if Self.remainder(of: components, below: gitDirectory) != nil
            || Self.remainder(of: components, below: commonDirectory) != nil {
            return false
        }
        guard let rest = Self.remainder(of: components, below: root) else { return false }
        return !rest.contains("node_modules") && !rest.contains(".git")
    }

    private static func remainder(of components: [String], below directory: URL) -> [String]? {
        let base = directory.pathComponents
        guard components.count > base.count, components.starts(with: base) else { return nil }
        return Array(components.dropFirst(base.count))
    }
}
