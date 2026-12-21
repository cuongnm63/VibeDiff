import AppKit
import VibeDiffCore

/// The changed files, not yet committed or of the last commit, as a tree or as one list. Selecting a file selects it in the model.
final class ChangesViewController: SidebarListController {
    enum Source: Int { case uncommitted, lastCommit }

    private let model: ProjectModel
    private let store: WindowLayoutStore
    private var closedFolders: Set<String> = []
    private var revealedPath: String?
    /// Whether the message is open below the list, and the files have boxes.
    private(set) var isCommitting = false
    /// Files whose box the user changed; the others are checked unless git does not know them yet.
    private var choices: [String: Bool] = [:]
    let commitView = CommitView()
    var onCommit: (_ files: [ChangedFile], _ message: String, _ pushes: Bool) -> Void = { _, _, _ in }

    /// What is listed: the files that are not committed, or those the commit HEAD stands on changed.
    private(set) var source = Source.uncommitted
    let sourceControl = NSSegmentedControl()
    /// The commit HEAD stands on, and what it changed; nil before the first commit.
    private(set) var lastCommit: Commit?
    private(set) var lastFiles: [ChangedFile] = []
    private var lastTree = ChangeFolder.empty
    private var lastTask: Task<Void, Never>?
    /// A list of files, or a tree of folders.
    let layoutControl = IconChoice([("list.bullet", "Files as a list"), ("list.bullet.indent", "Files in their folders")])
    private let controls = NSStackView()

    override var titleView: NSView { sourceControl }
    override var titleButton: NSView? { layoutControl }

    init(model: ProjectModel, store: WindowLayoutStore) {
        self.model = model
        self.store = store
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
        sourceControl.segmentCount = 2
        sourceControl.trackingMode = .selectOne
        sourceControl.controlSize = .small
        sourceControl.font = .systemFont(ofSize: 11)
        for (index, (symbol, help)) in [("pencil", "What is not committed yet"), ("smallcircle.filled.circle", "What the last commit of the branch changed")].enumerated() {
            sourceControl.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index)
            sourceControl.setImageScaling(.scaleProportionallyDown, forSegment: index)
            sourceControl.setToolTip(help, forSegment: index)
        }
        sourceControl.selectedSegment = 0
        sourceControl.target = self
        sourceControl.action = #selector(sourceChosen(_:))
        sourceControl.setAccessibilityLabel("Changes")
        layoutControl.selected = store.changesAsList ? 0 : 1
        layoutControl.onChoose = { [weak self] index in
            guard let self else { return }
            store.changesAsList = index == 0
            layoutControl.selected = index
            showRows()
        }
        commitView.onCheckAll = { [weak self] in if let self { check(model.files) } }
        commitView.onClose = { [weak self] in self?.closeCommit() }
        commitView.onCommit = { [weak self] pushes in if let self { onCommit(checkedFiles, commitView.message, pushes) } }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func sourceChosen(_ sender: Any?) {
        show(Source(rawValue: sourceControl.selectedSegment) ?? .uncommitted)
    }

    func show(_ source: Source) {
        sourceControl.selectedSegment = source.rawValue
        guard source != self.source else { return }
        self.source = source
        if source == .lastCommit { closeCommit() }
        revealedPath = nil
        update()
    }

    private var asList: Bool { store.changesAsList }

    private func choose(_ id: String) {
        let files = source == .uncommitted ? model.files : lastFiles
        if let file = files.first(where: { $0.path == id }) { model.selection = file }
    }

    override func update() {
        guard isViewLoaded else { return }
        updateCommit()
        readLastCommit()
        sourceControl.setLabel("Uncommitted \(model.files.count)", forSegment: 0)
        sourceControl.setLabel(lastCommit == nil ? "Last Commit" : "Last Commit \(lastFiles.count)", forSegment: 1)
        sourceControl.setToolTip(lastCommit.map { "\($0.subject)\n\($0.shortID) \u{00B7} \($0.author)" } ?? "What the last commit of the branch changed", forSegment: 1)
        errorLabel.stringValue = model.displayedError ?? ""
        errorLabel.isHidden = model.displayedError == nil
        let shown = source == .uncommitted ? model.files : lastFiles
        emptyLabel.stringValue = source == .uncommitted ? "No changes" : lastCommit == nil ? "No commits yet" : "The last commit changed no files"
        emptyLabel.isHidden = !shown.isEmpty || model.displayedError != nil

        let selected = model.selection.flatMap { file -> String? in
            switch source {
            case .uncommitted: file.status == .unchanged || file.revision != nil ? nil : file.path
            case .lastCommit: file.revision?.commit == lastCommit?.id && file.revision?.pullRequest == nil ? file.path : nil
            }
        }
        // Another file opens the folders around it; a rebuilt list leaves them, the scrolling and the keyboard's row alone.
        let isNew = selected != revealedPath
        if isNew, let selected { closedFolders = closedFolders.filter { !selected.hasPrefix($0 + "/") } }
        showRows()
        guard isNew || list.selectedRow == nil else { return }
        revealedPath = selected
        list.select(selected, revealing: isNew)
    }

    /// Again only when HEAD stands on another commit, such as after a commit.
    private func readLastCommit() {
        guard lastTask == nil else { return }
        let known = lastCommit?.id
        lastTask = Task { [weak self, model] in
            enum Found { case noCommits, same, commit(Commit, [ChangedFile]) }
            let found: Found? = try? await model.read { git in
                guard let id = try await git.headCommit() else { return Found.noCommits }
                guard id != known, let commit = try await git.history(.branch("HEAD"), limit: 1).first else { return Found.same }
                return Found.commit(commit, try await git.files(of: commit.revision))
            }
            guard let self else { return }
            lastTask = nil
            switch found {
            case .commit(let commit, let files)?: (lastCommit, lastFiles, lastTree) = (commit, files, ChangeFolder.tree(of: files))
            case .noCommits?: (lastCommit, lastFiles, lastTree) = (nil, [], .empty)
            case .same?, nil: return
            }
            update()
        }
    }

    private func showRows() {
        var rows: [TreeRow] = []
        var checkedCounts: [String: Int] = [:]
        let committing = isCommitting && source == .uncommitted
        @discardableResult func count(_ folder: ChangeFolder) -> Int {
            let count = folder.folders.reduce(folder.files.count(where: isChecked)) { $0 + count($1) }
            checkedCounts[folder.path] = count
            return count
        }
        let tree = source == .uncommitted ? model.changeTree : lastTree
        if committing { count(tree) }
        func state(_ checked: Int, of total: Int) -> NSControl.StateValue? {
            committing ? checked == 0 ? .off : checked == total ? .on : .mixed : nil
        }
        func add(_ folder: ChangeFolder, depth: Int) {
            for inner in folder.folders {
                let isOpen = !closedFolders.contains(inner.path)
                rows.append(TreeRow(inner, depth: depth, isOpen: isOpen, check: state(checkedCounts[inner.path] ?? 0, of: inner.count)))
                if isOpen { add(inner, depth: depth + 1) }
            }
            rows += folder.files.map { TreeRow($0, depth: depth, check: state(isChecked($0) ? 1 : 0, of: 1)) }
        }
        if asList {
            let files = (source == .uncommitted ? model.files : lastFiles).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            rows = files.map { TreeRow($0, depth: 0, check: state(isChecked($0) ? 1 : 0, of: 1), showsFolder: true) }
        } else {
            add(tree, depth: 0)
        }
        list.show(rows)
    }

    // MARK: Committing

    private func isChecked(_ file: ChangedFile) -> Bool { choices[file.path] ?? !file.isUntracked }
    var checkedFiles: [ChangedFile] { model.files.filter(isChecked) }

    /// Opens the message below the list, with the keyboard in it.
    func openCommit() {
        loadViewIfNeeded()
        show(.uncommitted)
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

    /// What was committed stays in sight, for the review.
    func committed(_ message: String) {
        commitView.clear(message)
        closeCommit()
        show(.lastCommit)
    }

    private func updateCommit() {
        guard isCommitting else { return }
        // Another list, or a merge that is committed as a whole.
        guard model.operation == nil else { return closeCommit() }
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

extension TreeRow {
    init(_ folder: ChangeFolder, depth: Int, isOpen: Bool, check: NSControl.StateValue? = nil) {
        self.init(id: Self.folderID(folder.path), name: folder.name, depth: depth, kind: .folder(isOpen: isOpen), icon: .folder(folder.path, isOpen: isOpen),
                  trailing: "\(folder.count)", toolTip: folder.path, check: check)
    }

    /// `showsFolder`: in a list of files, the folder follows the name.
    init(_ file: ChangedFile, depth: Int, check: NSControl.StateValue? = nil, showsFolder: Bool = false) {
        let folder = (file.path as NSString).deletingLastPathComponent
        self.init(id: file.path, name: (file.path as NSString).lastPathComponent, depth: depth, icon: .file(file.path), mark: FileMark(file),
                  trailing: showsFolder ? folder : "", toolTip: file.oldPath.map { "\($0) \u{2192} \(file.path)" } ?? file.path, check: check)
    }
}

/// Symbols of which one is chosen, as the diff modes are.
final class IconChoice: NSStackView {
    let buttons: [IconButton]
    var onChoose: (Int) -> Void = { _ in }
    var selected = 0 { didSet { showSelected() } }

    init(_ choices: [(symbol: String, title: String)]) {
        buttons = choices.enumerated().map { index, choice in
            let button = IconButton(choice.symbol, choice.title, size: 20, pointSize: 11)
            button.tag = index
            return button
        }
        super.init(frame: .zero)
        spacing = 2
        for button in buttons {
            button.target = self
            button.action = #selector(clicked(_:))
            addArrangedSubview(button)
        }
        showSelected()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func showSelected() {
        for button in buttons {
            button.isOpen = button.tag == selected
            button.contentTintColor = button.tag == selected ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(button.tag == selected)
        }
    }

    @objc private func clicked(_ sender: NSButton) { onChoose(sender.tag) }
}
