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
        RecentList.connect(list, to: recent, current: current) { [weak self] in
            self?.dropdown?.close()
            return self?.window
        }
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
