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
            if openFolders.remove(id) == nil { openFolders.insert(id) }
            store.openFolders = openFolders
            showRows()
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
            // Nothing is kept for a list that is not shown.
            shownTree = nil
            shownFiles = []
            changed = [:]
            changedFolders = []
            list.show([])
        }
        errorLabel.stringValue = model.errorMessage ?? ""
        errorLabel.isHidden = model.errorMessage == nil
        emptyLabel.stringValue = shownTree == nil ? "Loading\u{2026}" : "No files"
        emptyLabel.isHidden = !list.rows.isEmpty || model.errorMessage != nil
        let selected = model.selection?.path
        if selected != selectedPath {
            selectedPath = selected
            list.select(selected, revealing: true)
        }
    }

    private func showRows() {
        guard let tree = shownTree else { return }
        var rows: [TreeRow] = []
        func add(_ folder: String, depth: Int) {
            for entry in tree.entries(in: folder) {
                let path = folder.isEmpty ? entry.name : folder + "/" + entry.name
                if entry.isFolder {
                    let isOpen = openFolders.contains(path)
                    rows.append(TreeRow(id: path, name: entry.name, depth: depth, kind: .folder(isOpen: isOpen), symbol: "folder",
                                        toolTip: path, isMarked: changedFolders.contains(path)))
                    if isOpen { add(path, depth: depth + 1) }
                } else {
                    rows.append(TreeRow(id: path, name: entry.name, depth: depth, status: changed[path]?.status, toolTip: path))
                }
            }
        }
        add("", depth: 0)
        list.show(rows)
    }
}
