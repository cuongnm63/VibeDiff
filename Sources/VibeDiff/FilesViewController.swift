import AppKit
import VibeDiffCore

/// All files of the project as a tree below its top folder; folders are read from the compact list when they are opened.
final class FilesViewController: SidebarListController {
    private let model: ProjectModel
    private let store: ProjectStore
    private var openFolders: Set<String>
    private var isRootOpen: Bool { didSet { store.isRootClosed = !isRootOpen } }
    private var shownTree: FileTree? { didSet { entries = [:] } }
    /// Of the folders that were open: looked up and sorted once.
    private var entries: [String: [FileTree.Entry]] = [:]
    private var shownFiles: [ChangedFile] = []
    private var changed: [String: ChangedFile] = [:]
    private var changedFolders: Set<String> = []
    private var selectedPath: String?
    /// Looked for until the files are read, and `until` then if it is not among them yet.
    private var wanted: (path: String, until: Date)?
    /// After a double click or Return.
    var onOpened: () -> Void = {}

    init(model: ProjectModel, store: ProjectStore) {
        self.model = model
        self.store = store
        openFolders = store.openFolders
        isRootOpen = !store.isRootClosed
        super.init(label: "Files")
        titleLabel.stringValue = "Files"
        list.opensOnDoubleClick = true
        list.allowsMultipleSelection = true
        list.onOpen = { [weak self] in
            self?.choose($0.id)
            self?.model.keepSelection()
            self?.onOpened()
        }
        list.onToggle = { [weak self] id in
            guard let self else { return }
            let path = TreeRow.folderPath(id)
            if id == TreeRow.rootID {
                isRootOpen.toggle()
            } else {
                if openFolders.remove(path) == nil { openFolders.insert(path) }
                store.openFolders = openFolders
            }
            showRows()
            if list.selectedRow == nil { list.select(model.selection?.path, revealing: false) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func choose(_ path: String) {
        if let file = changed[path], model.lists(file) { model.selection = file } else { model.open(path: path) }
    }

    /// Opens the folders around a file or folder, the folder too, and selects it.
    func reveal(_ path: String, isNew: Bool = false) {
        wanted = (path, isNew ? Date(timeIntervalSinceNow: 5) : .distantPast)
        update()
    }

    private func revealWanted() {
        guard let (path, until) = wanted, let tree = shownTree else { return }
        let isFolder = !tree.contains(path), isThere = !isFolder || !tree.entries(in: path).isEmpty
        if isThere || until < Date() { wanted = nil }
        guard isThere else { return }
        if !isRootOpen { isRootOpen = true }
        var folder = isFolder ? path : (path as NSString).deletingLastPathComponent
        while !folder.isEmpty {
            openFolders.insert(folder)
            folder = (folder as NSString).deletingLastPathComponent
        }
        store.openFolders = openFolders
        showRows()
        if list.select(isFolder ? TreeRow.folderID(path) : path, revealing: true) { list.centerSelection() }
    }

    override func update() {
        guard isViewLoaded else { return }
        defer { revealWanted() }
        if let tree = model.fileTree, tree != shownTree || model.allChanges != shownFiles {
            shownTree = tree
            shownFiles = model.allChanges
            changed = Dictionary(shownFiles.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
            changedFolders = []
            for file in shownFiles {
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
        // What was chosen in the list stays so while the open file is in a closed folder.
        if selected != selectedPath, list.selectedRow == nil || list.selectedRow?.id == selectedPath || list.rows.contains(where: { $0.id == selected }) { selectedPath = list.select(selected, revealing: true) ? selected : nil }
    }

    private func showRows() {
        guard let tree = shownTree, let root = model.root else { return }
        var rows = [TreeRow(id: TreeRow.rootID, name: root.lastPathComponent, kind: .folder(isOpen: isRootOpen), icon: .folder(root.lastPathComponent, isOpen: isRootOpen),
                            toolTip: (root.path as NSString).abbreviatingWithTildeInPath, isMarked: !changed.isEmpty)]
        func add(_ folder: String, depth: Int) {
            let inner = entries[folder] ?? tree.entries(in: folder)
            entries[folder] = inner
            for entry in inner where !(entry.isFolder && ProjectModel.editorFolders.contains(entry.name)) {
                let path = folder.isEmpty ? entry.name : folder + "/" + entry.name
                if entry.isFolder {
                    let isOpen = openFolders.contains(path)
                    rows.append(TreeRow(id: TreeRow.folderID(path), name: entry.name, depth: depth, kind: .folder(isOpen: isOpen), icon: .folder(path, isOpen: isOpen),
                                        toolTip: path, isMarked: changedFolders.contains(path)))
                    if isOpen { add(path, depth: depth + 1) }
                } else {
                    rows.append(TreeRow(id: path, name: entry.name, depth: depth, icon: .file(path), mark: changed[path].flatMap { FileMark($0) }, toolTip: path))
                }
            }
        }
        if isRootOpen { add("", depth: 1) }
        list.show(rows)
    }
}
