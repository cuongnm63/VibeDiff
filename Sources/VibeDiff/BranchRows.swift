import VibeDiffCore

/// Branches in a `FilterListView`: for the button of the header and the filter of the git log.
enum BranchRows {
    private static func isCurrent(_ branch: Branch, _ head: GitHead?) -> Bool { !branch.isRemote && head == .branch(branch.name) }

    private static func arrow(_ count: Int?) -> String { count.map { "\u{2193} \($0)" } ?? "" }

    static func flat(_ branches: [Branch], head: GitHead?, dates: [String: String] = [:], new: [String: Int] = [:]) -> [FilterListView.Row] {
        branches.map { .init(id: $0.reference, title: $0.name, trailing: dates[$0.reference] ?? "", isCurrent: isCurrent($0, head), news: arrow(new[$0.reference]), symbol: "arrow.triangle.branch") }
    }

    static let submodulePrefix = "submodule\0"

    /// `new`: how many commits a pull of each would bring, by path.
    static func submodules(_ found: [Submodule], new: [String: Int] = [:], depth: Int = 0) -> [FilterListView.Row] {
        found.map { item in
            .init(id: submodulePrefix + item.path, title: item.path, trailing: item.head.map { $0.title + (item.isAtRecorded ? "" : " \u{2022}") } ?? "not downloaded",
                  depth: depth, news: arrow(new[item.path]), symbol: "shippingbox")
        }
    }

    /// `Local` and `Remote`, each with its folders. One is closed, unless the current branch is in it or it is a remote. `open`: those that were opened or closed by hand. `new`: how many commits a pull would bring.
    static func tree(_ branches: [Branch], head: GitHead?, dates: [String: String] = [:], new: [String: Int] = [:], open: [String: Bool]) -> [FilterListView.Row] {
        var rows: [FilterListView.Row] = []
        func add(_ folder: BranchFolder, id: String, depth: Int, opensAll: Bool) {
            for inner in folder.folders {
                let own = id + inner.path, isOpen = open[own] ?? (opensAll || inner.contains { isCurrent($0, head) })
                rows.append(.init(id: own, title: inner.name, toolTip: inner.path, trailing: "\(inner.count)", depth: depth, isOpen: isOpen, news: !isOpen && inner.contains { new[$0.reference] != nil } ? "\u{2193}" : "", symbol: "folder"))
                if isOpen { add(inner, id: id, depth: depth + 1, opensAll: false) }
            }
            for entry in folder.entries {
                rows.append(.init(id: entry.branch.reference, title: entry.name, toolTip: entry.branch.name, trailing: dates[entry.branch.reference] ?? "", isCurrent: isCurrent(entry.branch, head),
                                  depth: depth, news: arrow(new[entry.branch.reference]), symbol: "arrow.triangle.branch"))
            }
        }
        for (title, isRemote) in [("Local", false), ("Remote", true)] {
            let tree = BranchFolder(of: branches.filter { $0.isRemote == isRemote }), isOpen = open[title] ?? true
            guard tree.count > 0 else { continue }
            rows.append(.init(id: title, title: title, trailing: "\(tree.count)", isOpen: isOpen))
            if isOpen { add(tree, id: title + "/", depth: 1, opensAll: isRemote) }
        }
        return rows
    }
}
