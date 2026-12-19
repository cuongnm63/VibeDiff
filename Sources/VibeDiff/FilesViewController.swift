import AppKit
import VibeDiffCore

/// All files of the project as a tree; folders are read from the compact list when they are opened.
final class FilesViewController: SidebarListController {
    private let model: ProjectModel
    private let store: ProjectStore
    private var openFolders: Set<String>
    private var shownTree: FileTree?
    private var shownFiles: [ChangedFile] = []
    private var changed: [String: ChangedFile] = [:]
    private var changedFolders: Set<String> = []
    private var selectedPath: String?

    init(model: ProjectModel, store: ProjectStore) {
        self.model = model
        self.store = store
        openFolders = store.openFolders
        super.init(label: "Files")
        titleLabel.stringValue = "Files"
        list.onOpen = { [weak self] in self?.choose($0.id) }
        list.onMove = { [weak self] in self?.choose($0.id) }
        list.onToggle = { [weak self] id in
            guard let self else { return }
            let path = TreeRow.folderPath(id)
            if openFolders.remove(path) == nil { openFolders.insert(path) }
            store.openFolders = openFolders
            showRows()
            if list.selectedRow == nil { list.select(model.selection?.path, revealing: false) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func choose(_ path: String) {
        if let file = changed[path] { model.selection = file } else { model.open(path: path) }
    }

    override func update() {
        guard isViewLoaded else { return }
        if let tree = model.fileTree, tree != shownTree || model.files != shownFiles {
            shownTree = tree
            shownFiles = model.files
            changed = Dictionary(model.files.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
            changedFolders = []
            for file in model.files {
                var folder = (file.path as NSString).deletingLastPathComponent
                while !folder.isEmpty, changedFolders.insert(folder).inserted { folder = (folder as NSString).deletingLastPathComponent }
            }
            showRows()
        } else if model.fileTree == nil, shownTree != nil {
            // The paths are dropped while the list is not shown; its few rows stay, with the scrolling and the selection.
            shownTree = nil
            shownFiles = []
            changed = [:]
            changedFolders = []
        }
        errorLabel.stringValue = model.errorMessage ?? ""
        errorLabel.isHidden = model.errorMessage == nil
        emptyLabel.stringValue = shownTree == nil ? "Loading\u{2026}" : "No files"
        emptyLabel.isHidden = !list.rows.isEmpty || model.errorMessage != nil
        let selected = model.selection?.path
        // Not found yet, when its folder is closed or the files are not read: it is looked for again after the next change.
        if selected != selectedPath { selectedPath = list.select(selected, revealing: true) ? selected : nil }
    }

    private func showRows() {
        guard let tree = shownTree else { return }
        var rows: [TreeRow] = []
        func add(_ folder: String, depth: Int) {
            for entry in tree.entries(in: folder) {
                let path = folder.isEmpty ? entry.name : folder + "/" + entry.name
                if entry.isFolder {
                    let isOpen = openFolders.contains(path)
                    rows.append(TreeRow(id: TreeRow.folderID(path), name: entry.name, depth: depth, kind: .folder(isOpen: isOpen), symbol: "folder",
                                        toolTip: path, isMarked: changedFolders.contains(path)))
                    if isOpen { add(path, depth: depth + 1) }
                } else {
                    rows.append(TreeRow(id: path, name: entry.name, depth: depth, status: changed[path]?.status,
                                        isConflicted: changed[path]?.isConflicted ?? false, toolTip: path))
                }
            }
        }
        add("", depth: 0)
        list.show(rows)
    }
}
