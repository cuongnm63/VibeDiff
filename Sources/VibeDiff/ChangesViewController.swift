import AppKit
import VibeDiffCore

/// The changed files as a tree. Selecting a file selects it in the model.
final class ChangesViewController: SidebarListController {
    private let model: ProjectModel
    private var closedFolders: Set<String> = []
    private var revealedPath: String?

    init(model: ProjectModel) {
        self.model = model
        super.init(label: "Changed files")
        // The file that is already selected can be chosen again: that ends a visit from a search.
        list.onOpen = { [weak self] in self?.choose($0.id) }
        list.onMove = { [weak self] in self?.choose($0.id) }
        list.onToggle = { [weak self] id in
            guard let self else { return }
            let path = TreeRow.folderPath(id)
            if closedFolders.remove(path) == nil { closedFolders.insert(path) }
            showRows()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func choose(_ id: String) {
        if let file = model.files.first(where: { $0.path == id }) { model.selection = file }
    }

    override func update() {
        guard isViewLoaded else { return }
        titleLabel.stringValue = "Changes (\(model.files.count))"
        errorLabel.stringValue = model.displayedError ?? ""
        errorLabel.isHidden = model.displayedError == nil
        emptyLabel.stringValue = model.baseline == .uncommitted && model.hasCommitsSinceOpened
            ? "No uncommitted changes.\nChoose \u{201C}Since Opened\u{201D} at the top of the window to see what was committed since this window was opened."
            : "No changes"
        emptyLabel.isHidden = !model.files.isEmpty || model.displayedError != nil

        let selected = model.selection.flatMap { $0.status == .unchanged ? nil : $0.path }
        // Another file opens the folders around it; a rebuilt list leaves them, the scrolling and the keyboard's row alone.
        let isNew = selected != revealedPath
        if isNew, let selected { closedFolders = closedFolders.filter { !selected.hasPrefix($0 + "/") } }
        showRows()
        guard isNew || list.selectedRow == nil else { return }
        revealedPath = selected
        list.select(selected, revealing: isNew)
    }

    private func showRows() {
        var rows: [TreeRow] = []
        func add(_ folder: ChangeFolder, depth: Int) {
            for inner in folder.folders {
                let isOpen = !closedFolders.contains(inner.path)
                rows.append(TreeRow(id: TreeRow.folderID(inner.path), name: inner.name, depth: depth, kind: .folder(isOpen: isOpen), symbol: "folder",
                                    trailing: "\(inner.count)", toolTip: inner.path))
                if isOpen { add(inner, depth: depth + 1) }
            }
            for file in folder.files {
                let path = file.oldPath.map { "\($0) \u{2192} \(file.path)" } ?? file.path
                rows.append(TreeRow(id: file.path, name: (file.path as NSString).lastPathComponent, depth: depth, status: file.status,
                                    isConflicted: file.isConflicted, toolTip: file.isConflicted ? path + "\nIn conflict" : path))
            }
        }
        add(model.changeTree, depth: 0)
        list.show(rows)
    }
}
