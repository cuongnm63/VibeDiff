import AppKit
import VibeDiffCore

/// The changed files as a tree. Selecting a file selects it in the model.
final class ChangesViewController: SidebarListController {
    private let model: ProjectModel
    private var closedFolders: Set<String> = []
    private var revealedPath: String?
    /// Whether the message is open below the list, and the files have boxes.
    private(set) var isCommitting = false
    /// Files whose box the user changed; the others are checked unless git does not know them yet.
    private var choices: [String: Bool] = [:]
    let commitView = CommitView()
    /// Says how many files are left out because git does not know them, and lists them.
    let unversionedButton = NSButton(title: "", target: nil, action: nil)
    override var titleButton: NSButton? { unversionedButton }
    var onUnversioned: () -> Void = {}
    var onCommit: (_ files: [ChangedFile], _ message: String, _ pushes: Bool) -> Void = { _, _, _ in }

    init(model: ProjectModel) {
        self.model = model
        super.init(label: "Changed files")
        list.allowsMultipleSelection = true
        // The file that is already selected can be chosen again: that ends a visit from a search.
        list.onOpen = { [weak self] in
            self?.choose($0.id)
            self?.model.keepSelection()
        }
        list.onMove = { [weak self] in self?.choose($0.id) }
        list.onToggle = { [weak self] id in
            guard let self else { return }
            let path = TreeRow.folderPath(id)
            if closedFolders.remove(path) == nil { closedFolders.insert(path) }
            showRows()
        }
        list.onCheck = { [weak self] in self?.check($0) }
        unversionedButton.isBordered = false
        unversionedButton.refusesFirstResponder = true
        unversionedButton.target = self
        unversionedButton.action = #selector(unversionedClicked(_:))
        commitView.onCheckAll = { [weak self] in if let self { check(model.files) } }
        commitView.onClose = { [weak self] in self?.closeCommit() }
        commitView.onCommit = { [weak self] pushes in if let self { onCommit(checkedFiles, commitView.message, pushes) } }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func unversionedClicked(_ sender: Any?) { onUnversioned() }

    private func choose(_ id: String) {
        if let file = model.files.first(where: { $0.path == id }) { model.selection = file }
    }

    override func update() {
        guard isViewLoaded else { return }
        updateCommit()
        titleLabel.stringValue = "Changes (\(model.files.count))"
        let count = model.unversioned.count
        unversionedButton.isHidden = count == 0
        unversionedButton.attributedTitle = NSAttributedString(string: model.showsUnversioned ? "Hide Unversioned" : "\(count) unversioned", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        unversionedButton.toolTip = model.showsUnversioned ? "List only what git knows" : "New files that were not added to git. Click to list them."
        errorLabel.stringValue = model.displayedError ?? ""
        errorLabel.isHidden = model.displayedError == nil
        emptyLabel.stringValue = model.baseline == .uncommitted && model.hasCommitsSinceOpened
            ? "No uncommitted changes.\nChoose \u{201C}Since Opened\u{201D} at the top of the window to see what was committed since this window was opened."
            : "No changes"
        emptyLabel.isHidden = !model.files.isEmpty || model.displayedError != nil

        let selected = model.selection.flatMap { $0.status == .unchanged || $0.revision != nil ? nil : $0.path }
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
        var checkedCounts: [String: Int] = [:]
        @discardableResult func count(_ folder: ChangeFolder) -> Int {
            let count = folder.folders.reduce(folder.files.count(where: isChecked)) { $0 + count($1) }
            checkedCounts[folder.path] = count
            return count
        }
        if isCommitting { count(model.changeTree) }
        func state(_ checked: Int, of total: Int) -> NSControl.StateValue? {
            isCommitting ? checked == 0 ? .off : checked == total ? .on : .mixed : nil
        }
        func add(_ folder: ChangeFolder, depth: Int) {
            for inner in folder.folders {
                let isOpen = !closedFolders.contains(inner.path)
                rows.append(TreeRow(id: TreeRow.folderID(inner.path), name: inner.name, depth: depth, kind: .folder(isOpen: isOpen), icon: .folder(inner.path, isOpen: isOpen),
                                    trailing: "\(inner.count)", toolTip: inner.path,
                                    check: state(checkedCounts[inner.path] ?? 0, of: inner.count)))
                if isOpen { add(inner, depth: depth + 1) }
            }
            for file in folder.files {
                rows.append(TreeRow(id: file.path, name: (file.path as NSString).lastPathComponent, depth: depth, icon: .file(file.path), mark: FileMark(file),
                                    toolTip: file.oldPath.map { "\($0) \u{2192} \(file.path)" } ?? file.path,
                                    check: state(isChecked(file) ? 1 : 0, of: 1)))
            }
        }
        add(model.changeTree, depth: 0)
        list.show(rows)
    }

    // MARK: Committing

    private func isChecked(_ file: ChangedFile) -> Bool { choices[file.path] ?? !file.isUntracked }
    var checkedFiles: [ChangedFile] { model.files.filter(isChecked) }

    /// Opens the message below the list, with the keyboard in it.
    func openCommit() {
        loadViewIfNeeded()
        if !isCommitting {
            isCommitting = true
            commitView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(commitView)
            listBottom.isActive = false
            NSLayoutConstraint.activate([
                commitView.topAnchor.constraint(equalTo: list.bottomAnchor),
                commitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                commitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                commitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            update()
        }
        commitView.focus()
    }

    /// The message stays for the next time.
    func closeCommit() {
        guard isCommitting else { return }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: commitView) == true
        isCommitting = false
        commitView.removeFromSuperview()
        listBottom.isActive = true
        showRows()
        if hadFocus { list.focus() }
    }

    func committed(_ message: String) {
        commitView.clear(message)
        closeCommit()
    }

    private func updateCommit() {
        guard isCommitting else { return }
        // Another list, or a merge that is committed as a whole.
        guard model.baseline == .uncommitted, model.operation == nil else { return closeCommit() }
        if model.isListCurrent, !choices.isEmpty {
            let paths = Set(model.files.map(\.path))
            choices = choices.filter { paths.contains($0.key) }
        }
        let isOnBranch = if case .branch? = model.head { true } else { false }
        commitView.show(checked: model.files.count(where: isChecked), of: model.files.count,
                        canRun: model.isListCurrent && model.activity == nil, canPush: isOnBranch)
    }

    private func check(_ id: String) {
        check(id.hasSuffix("/") ? model.files.filter { $0.path.hasPrefix(id) } : model.files.filter { $0.path == id })
    }

    /// All of them, or none if all are.
    private func check(_ files: [ChangedFile]) {
        let isOn = !files.allSatisfy(isChecked)
        for file in files { choices[file.path] = isOn }
        updateCommit()
        showRows()
    }
}
