import AppKit
import VibeDiffCore

/// Fills a list with the recent projects, for the header and the welcome window: in their groups, or by name while something is typed.
enum RecentList {
    private static let groupPrefix = "group:"

    /// `window`: where a group is made or changed. Returns what reads the list again.
    @discardableResult
    static func connect(_ list: FilterListView, to recent: RecentProjects, current: String? = nil, showsDetails: Bool = false, window: @escaping () -> NSWindow?) -> () -> Void {
        var missing: Set<String> = []
        let dates = RelativeDateTimeFormatter()
        let show = { [weak list] in
            guard let list else { return }
            let entries = recent.entries, groups = recent.groups
            let names = Dictionary(grouping: entries, by: \.name)
            @MainActor func row(_ entry: RecentProjects.Entry, group: String?, depth: Int = 0) -> FilterListView.Row {
                // Without details only projects of the same name say where they are.
                let place = showsDetails || names[entry.name, default: []].count > 1 ? entry.shownPath : nil
                return .init(id: entry.path, title: entry.name, detail: [group, place].compactMap(\.self).joined(separator: "  \u{00B7}  "), toolTip: entry.shownPath,
                             trailing: showsDetails ? entry.openedAt.map { dates.localizedString(for: $0, relativeTo: .now) } ?? "" : "",
                             isCurrent: entry.path == current, isMissing: missing.contains(entry.path), depth: depth)
            }
            list.rows = entries.map { row($0, group: groups[$0.path]) }
            let inGroups = Dictionary(grouping: entries.filter { groups[$0.path] != nil }) { groups[$0.path]! }, closed = recent.closedGroups
            guard !inGroups.isEmpty else { return list.tree = nil }
            list.tree = inGroups.keys.sorted(by: BranchFolder.isBefore).flatMap { name -> [FilterListView.Row] in
                let inner = inGroups[name]!, isOpen = !closed.contains(name)
                return [.init(id: groupPrefix + name, title: name, trailing: "\(inner.count)", isOpen: isOpen, symbol: "folder")] + (isOpen ? inner.map { row($0, group: nil, depth: 1) } : [])
            } + entries.filter { groups[$0.path] == nil }.map { row($0, group: nil) }
        }
        list.onToggle = { row in
            let name = String(row.id.dropFirst(groupPrefix.count))
            recent.closedGroups = row.isOpen == true ? recent.closedGroups.union([name]) : recent.closedGroups.subtracting([name])
            show()
        }
        list.contextMenu = { row in
            func quoted(_ name: String) -> String { "\u{201C}\(name)\u{201D}" }
            @MainActor func change(_ title: String, _ work: @escaping () -> Void) -> MenuAction {
                MenuAction(title) {
                    work()
                    show()
                }
            }
            if row.isOpen != nil {
                let name = String(row.id.dropFirst(groupPrefix.count))
                return [
                    MenuAction("Edit \(quoted(name))\u{2026}") { GroupSheet.open(name, in: recent, over: window(), then: show) },
                    change("Ungroup \(quoted(name))") { recent.renameGroup(name, to: nil) },
                ]
            }
            let own = recent.groups[row.id]
            return Set(recent.groups.values).filter { $0 != own }.sorted(by: BranchFolder.isBefore).map { name in change("Move to \(quoted(name))") { recent.setGroup(name, of: row.id) } }
                + [MenuAction("New Group\u{2026}") { GroupSheet.open(nil, checking: [row.id], in: recent, over: window(), then: show) }]
                + (own.map { name in [change("Take out of \(quoted(name))") { recent.setGroup(nil, of: row.id) }] } ?? [])
        }
        list.onRemove = { row in
            recent.remove(row.id)
            show()
        }
        show()
        Task {
            missing = await RecentProjects.missing(recent.entries.map(\.path))
            if !missing.isEmpty { show() }
        }
        return show
    }
}
