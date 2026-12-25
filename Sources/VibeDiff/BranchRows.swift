import VibeDiffCore

/// Branches in a `FilterListView`: for the button of the header and the filter of the git log.
enum BranchRows {
    private static func isCurrent(_ branch: Branch, _ head: GitHead?) -> Bool { !branch.isRemote && head == .branch(branch.name) }

    private static func arrow(_ count: Int?) -> String { count.map { "\u{2193} \($0)" } ?? "" }

    static func flat(_ branches: [Branch], head: GitHead?, dates: [String: String] = [:], new: [String: Int] = [:]) -> [FilterListView.Row] {
        branches.map { .init(id: $0.reference, title: $0.name, trailing: dates[$0.reference] ?? "", isCurrent: isCurrent($0, head), news: arrow(new[$0.reference]), symbol: "arrow.triangle.branch") }
    }

    /// `Local` and `Remote`, each with its folders. One is closed, unless the current branch is in it or it is a remote. `open`: those that were opened or closed by hand. `new`: how many commits a pull would bring.
    static func tree(_ branches: [Branch], head: GitHead?, dates: [String: String] = [:], new: [String: Int] = [:], open: [String: Bool]) -> [FilterListView.Row] {
        var rows: [FilterListView.Row] = []
        for (title, isRemote) in [("Local", false), ("Remote", true)] {
            let tree = BranchFolder(of: branches.filter { $0.isRemote == isRemote }), isOpen = open[title] ?? true
            guard tree.count > 0 else { continue }
            rows.append(.init(id: title, title: title, trailing: "\(tree.count)", isOpen: isOpen))
            if isOpen { rows += folders(tree, id: title + "/", depth: 1, opensAll: isRemote, head: head, dates: dates, new: new, open: open) }
        }
        return rows
    }

    /// `prefix` comes before the reference in the id of a branch, and `id` before the path in that of a folder.
    fileprivate static func folders(_ top: BranchFolder, id: String, prefix: String = "", depth: Int, opensAll: Bool, head: GitHead?, dates: [String: String], new: [String: Int], open: [String: Bool]) -> [FilterListView.Row] {
        var rows: [FilterListView.Row] = []
        func add(_ folder: BranchFolder, depth: Int, opensAll: Bool) {
            for inner in folder.folders {
                let own = id + inner.path, isOpen = open[own] ?? (opensAll || inner.contains { isCurrent($0, head) })
                rows.append(.init(id: own, title: inner.name, toolTip: inner.path, trailing: "\(inner.count)", depth: depth, isOpen: isOpen, news: !isOpen && inner.contains { new[$0.reference] != nil } ? "\u{2193}" : "", symbol: "folder"))
                if isOpen { add(inner, depth: depth + 1, opensAll: false) }
            }
            for entry in folder.entries {
                rows.append(.init(id: prefix + entry.branch.reference, title: entry.name, toolTip: entry.branch.name, trailing: dates[entry.branch.reference] ?? "", isCurrent: isCurrent(entry.branch, head),
                                  depth: depth, news: arrow(new[entry.branch.reference]), symbol: "arrow.triangle.branch", isAside: !prefix.isEmpty))
            }
        }
        add(top, depth: depth, opensAll: opensAll)
        return rows
    }
}

/// The submodules in a `FilterListView`, each with its branches below it.
@MainActor
struct SubmoduleRows {
    struct Inside {
        var branches: [Branch] = [], dates: [String: String] = [:], new: [String: Int] = [:]
    }

    var found: [Submodule] = []
    /// How many commits a pull of each would bring, by path.
    var new: [String: Int] = [:]
    var inside: [String: Inside] = [:]
    private static let prefix = "submodule\0"

    private static func id(_ item: Submodule) -> String { prefix + item.path }

    func submodule(_ row: FilterListView.Row) -> Submodule? { found.first { Self.id($0) == row.id } }

    func branch(_ row: FilterListView.Row) -> (branch: Branch, place: String)? {
        for item in found where row.id.hasPrefix(Self.id(item) + "\0") {
            let reference = row.id.dropFirst(Self.id(item).count + 1)
            if let branch = inside[item.path]?.branches.first(where: { $0.reference == reference }) { return (branch, item.path) }
        }
        return nil
    }

    private func row(_ item: Submodule, depth: Int = 0, isOpen: Bool? = nil) -> FilterListView.Row {
        .init(id: Self.id(item), title: item.path, trailing: item.head.map { $0.title + (item.isAtRecorded ? "" : " \u{2022}") } ?? "not downloaded",
              depth: depth, isOpen: isOpen, news: new[item.path].map { "\u{2193} \($0)" } ?? "", symbol: "shippingbox", isAside: true, hasActions: true)
    }

    /// For typing: all of them, and which submodule a branch is in.
    var flat: [FilterListView.Row] {
        found.map { row($0) } + found.flatMap { item in
            let own = inside[item.path] ?? Inside()
            return BranchRows.flat(own.branches, head: item.head, dates: own.dates, new: own.new).map {
                var row = $0
                (row.id, row.detail, row.isAside) = (Self.id(item) + "\0" + row.id, item.path, true)
                return row
            }
        }
    }

    /// With many of them, only the names are there until one is opened.
    func tree(depth: Int, open: [String: Bool]) -> [FilterListView.Row] {
        found.flatMap { item -> [FilterListView.Row] in
            guard item.head != nil, let own = inside[item.path] else { return [row(item, depth: depth)] }
            let id = Self.id(item), isOpen = open[id] ?? (found.count <= 3)
            guard isOpen else { return [row(item, depth: depth, isOpen: false)] }
            let remote = BranchFolder(of: own.branches.filter(\.isRemote)), remoteID = id + "\0Remote", isRemoteOpen = open[remoteID] ?? false
            @MainActor func rows(_ top: BranchFolder, _ id: String, _ depth: Int, _ opensAll: Bool) -> [FilterListView.Row] {
                BranchRows.folders(top, id: id + "/", prefix: Self.id(item) + "\0", depth: depth, opensAll: opensAll, head: item.head, dates: own.dates, new: own.new, open: open)
            }
            var made = [row(item, depth: depth, isOpen: true)] + rows(BranchFolder(of: own.branches.filter { !$0.isRemote }), id + "\0Local", depth + 1, false)
            if remote.count > 0 {
                made.append(.init(id: remoteID, title: "Remote", trailing: "\(remote.count)", depth: depth + 1, isOpen: isRemoteOpen))
                if isRemoteOpen { made += rows(remote, remoteID, depth + 2, true) }
            }
            return made
        }
    }
}
