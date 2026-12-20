import AppKit
import VibeDiffCore

// MARK: Project

extension ProjectWindowController {
    func setUpHeader() {
        projectButton.target = self
        projectButton.action = #selector(switchProject(_:))
        projectButton.show(folder.lastPathComponent)
        projectButton.toolTip = (folder.path as NSString).abbreviatingWithTildeInPath
        branchButton.target = self
        branchButton.action = #selector(switchBranch(_:))
        branchButton.onSecondaryClick = { [weak self] in self?.showBranchMenu() }
        changes.onCommit = { [weak self] in self?.commit($0, $1, pushes: $2) }
        showBranch()
    }

    @objc func switchProject(_ sender: Any?) {
        guard let recent, !closesOpenDropdown(of: projectButton) else { return }
        let list = FilterListView(twoLines: false, label: "Recent projects")
        list.emptyText = "No recent projects"
        let current = RecentProjects.path(folder)
        RecentList.connect(list, to: recent, current: current)
        list.onChoose = { [weak self] row in
            self?.dropdown?.close()
            if row.id != current { self?.onOpenProject(URL(fileURLWithPath: row.id, isDirectory: true)) }
        }
        open(list, below: projectButton, footer: "Open Folder\u{2026}") { [weak self] in self?.onOpenFolder() }
    }

    /// Whether a dropdown was open at this button, or this very click has just closed it.
    func closesOpenDropdown(of button: NSButton) -> Bool {
        guard let dropdown, dropdown.button === button else { self.dropdown?.close(); return false }
        if dropdown.parent != nil { dropdown.close(); return true }
        return dropdown.wasClosedByCurrentEvent
    }

    func open(_ list: FilterListView, below button: NSButton, actions: [MenuAction] = [], footer: String? = nil, onFooter: @escaping () -> Void = {}) {
        guard let window else { return }
        list.marksOnlyPointed = true
        let panel = DropdownPanel(list: list, actions: actions, footer: footer, onFooter: onFooter)
        dropdown = panel
        (button as? QuietButton)?.isOpen = true
        panel.onClose = { [weak button] in (button as? QuietButton)?.isOpen = false }
        panel.open(below: button, of: window)
    }
}

/// Fills a list with the recent projects, for the header and the welcome window.
enum RecentList {
    static func connect(_ list: FilterListView, to recent: RecentProjects, current: String? = nil, showsDetails: Bool = false) {
        var missing: Set<String> = []
        let dates = RelativeDateTimeFormatter()
        let show = { [weak list] in
            let entries = recent.entries
            let names = Dictionary(grouping: entries, by: \.name)
            list?.rows = entries.map { entry in
                // Without details only projects of the same name say where they are.
                let detail = showsDetails || names[entry.name, default: []].count > 1 ? entry.shownPath : ""
                return .init(id: entry.path, title: entry.name, detail: detail, toolTip: entry.shownPath,
                      trailing: showsDetails ? entry.openedAt.map { dates.localizedString(for: $0, relativeTo: .now) } ?? "" : "",
                      isCurrent: entry.path == current, isMissing: missing.contains(entry.path))
            }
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
    }
}
