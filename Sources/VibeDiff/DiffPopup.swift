import AppKit
import VibeDiffCore

/// A window over the project's own, which Escape closes.
final class PopupPanel: NSPanel {
    init(title: String, content: NSViewController, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        minSize = NSSize(width: 480, height: 300)
        contentViewController = content
        setContentSize(size)
    }

    var onClose: () -> Void = {}

    /// At the right of the title.
    func addAccessory(_ view: NSView) {
        let holder = NSView(), accessory = NSTitlebarAccessoryViewController()
        view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(view)
        let size = view.fittingSize
        holder.frame = NSRect(x: 0, y: 0, width: size.width + 10, height: 28)
        NSLayoutConstraint.activate([view.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -10), view.centerYAnchor.constraint(equalTo: holder.centerYAnchor)])
        accessory.view = holder
        accessory.layoutAttribute = .trailing
        addTitlebarAccessoryViewController(accessory)
    }

    /// In the middle of `window`, a little to the side if it belongs to a sheet.
    func open(over window: NSWindow, offset: CGFloat = 0) {
        if !isVisible {
            let frame = window.frame
            setFrameOrigin(NSPoint(x: frame.midX - self.frame.width / 2 + offset, y: frame.midY - self.frame.height / 2))
            if let screen = window.screen { setFrame(constrainFrameRect(self.frame, to: screen), display: false) }
            window.addChildWindow(self, ordered: .above)
        }
        makeKeyAndOrderFront(nil)
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { close() } else { super.keyDown(with: event) } }

    override func close() {
        guard isVisible else { return super.close() }
        parent?.removeChildWindow(self)
        super.close()
        onClose()
    }
}

/// The changes of one file outside the tabs: the same view as there, with a model of its own that does nothing.
final class DiffPreview {
    let code: CodeViewController
    private let load: (ChangedFile) async throws -> LoadedFile
    private var task: Task<Void, Never>?
    private(set) var file: ChangedFile?

    init(folder: URL, mode: DiffMode, load: @escaping (ChangedFile) async throws -> LoadedFile) {
        code = CodeViewController(model: ProjectModel(folder: folder), mode: mode)
        self.load = load
    }

    private var isLoaded = false
    /// A file is on screen.
    var onLoad: () -> Void = {}

    /// `line`: from 1, marked and in the middle, with `text` marked everywhere.
    func show(_ new: ChangedFile, line: Int? = nil, marking text: String? = nil) {
        code.loadViewIfNeeded()
        if let line {
            code.codeView.drawsMarkedLine = true
            code.markedText = text
            code.showLine(line, of: new.id)
            if isLoaded, new.id == file?.id { return }
        }
        isLoaded = false
        task?.cancel()
        if new.id != file?.id { code.update() }
        file = new
        code.apply(selection: new, loaded: nil, hasChanges: true)
        task = Task { [weak self, load] in
            let loaded: LoadedFile
            do { loaded = try await load(new) } catch { loaded = .message((error as? GitError)?.message ?? error.localizedDescription) }
            guard !Task.isCancelled else { return }
            self?.isLoaded = true
            self?.code.apply(selection: new, loaded: loaded, hasChanges: true)
            self?.onLoad()
        }
    }

    func stop() { task?.cancel() }
}

/// The commits of a file or of some lines, above what the chosen one changed.
final class HistoryPopup: NSViewController {
    let log: GitLogViewController
    let preview: DiffPreview

    init(log: GitLogViewController, preview: DiffPreview) {
        self.log = log
        self.preview = preview
        super.init(nibName: nil, bundle: nil)
        log.onOpen = { [preview] in preview.show($0) }
        log.onMove = log.onOpen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView(), line = NSBox()
        line.boxType = .separator
        addChild(log)
        addChild(preview.code)
        for child in [log.view, line, preview.code.view] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
            NSLayoutConstraint.activate([child.leadingAnchor.constraint(equalTo: root.leadingAnchor), child.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        }
        NSLayoutConstraint.activate([
            log.view.topAnchor.constraint(equalTo: root.topAnchor),
            log.view.heightAnchor.constraint(equalTo: root.heightAnchor, multiplier: 0.32),
            line.topAnchor.constraint(equalTo: log.view.bottomAnchor),
            preview.code.view.topAnchor.constraint(equalTo: line.bottomAnchor),
            preview.code.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    func stop() {
        log.stop()
        preview.stop()
    }
}

/// What a revert would undo: the changes of one file, or a list of files with boxes.
final class RevertViewController: NSViewController {
    let files: [ChangedFile]
    private(set) var checked: Set<String>
    /// nil for a list, which shows the changes in a window of their own.
    let preview: DiffPreview?
    let list = TreeListView(label: "Files to revert")
    let allBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let revertButton = NSButton(title: "Revert", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    var onShow: (ChangedFile) -> Void = { _ in }
    /// nil: cancelled.
    var onDone: ([ChangedFile]?) -> Void = { _ in }

    init(files: [ChangedFile], checked: Set<String>, preview: DiffPreview?) {
        self.files = files
        self.checked = checked
        self.preview = preview
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var chosen: [ChangedFile] { preview == nil ? files.filter { checked.contains($0.path) } : files }

    override func loadView() {
        let title = NSTextField(labelWithString: preview == nil ? "Revert files" : "Revert \u{201C}\((files[0].path as NSString).lastPathComponent)\u{201D}?")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let text = NSTextField(wrappingLabelWithString: "\(preview == nil ? "The checked files go" : "The file goes") back to the latest commit\(preview != nil && files[0].status == .added ? ", which does not have it, so it is deleted" : "; new ones are deleted"). What is there now goes to the Trash."
            + (preview == nil ? " Click a file to see its changes." : ""))
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, action) in [(revertButton, #selector(revert(_:))), (cancelButton, #selector(cancel(_:))), (allBox, #selector(checkAll(_:)))] {
            button.target = self
            button.action = action
        }
        revertButton.hasDestructiveAction = true
        revertButton.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1B}"
        allBox.allowsMixedState = true
        let buttons = NSStackView(views: [NSView(), cancelButton, revertButton])
        let top = NSStackView(views: [title, text])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 4
        let middle: NSView
        if let preview {
            addChild(preview.code)
            middle = preview.code.view
            preview.show(files[0])
        } else {
            top.addArrangedSubview(allBox)
            top.setCustomSpacing(10, after: text)
            middle = list
            list.onCheck = { [weak self] in self?.check($0) }
            list.onReturn = { [weak self] in self?.confirm() }
            list.onOpen = { [weak self] row in if let self, let file = files.first(where: { $0.path == row.id }) { onShow(file) } }
        }
        let root = NSView()
        for child in [top, middle, buttons] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            middle.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            middle.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            middle.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            middle.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        view = root
        showRows()
    }

    private func showRows() {
        let count = chosen.count
        revertButton.title = count == 1 ? "Revert File" : "Revert \(count) Files"
        revertButton.isEnabled = count > 0
        guard preview == nil else { return }
        allBox.title = "\(count) of \(files.count) \(files.count == 1 ? "file" : "files")"
        allBox.state = count == 0 ? .off : count == files.count ? .on : .mixed
        list.show(files.map { TreeRow(id: $0.path, name: $0.path, icon: .file($0.path), mark: FileMark($0), toolTip: $0.path, check: checked.contains($0.path) ? .on : .off, checkLabel: "Revert") })
    }

    private func check(_ path: String) {
        if checked.remove(path) == nil { checked.insert(path) }
        showRows()
    }

    @objc private func checkAll(_ sender: Any?) {
        checked = checked.count == files.count ? [] : Set(files.map(\.path))
        showRows()
    }

    @objc private func revert(_ sender: Any?) { onDone(chosen) }
    private func confirm() { if revertButton.isEnabled { onDone(chosen) } else { NSSound.beep() } }

    /// Return from the code, which has no use for it.
    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode), event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) { confirm() } else { super.keyDown(with: event) }
    }
    @objc private func cancel(_ sender: Any?) { onDone(nil) }
}

/// What a commit or a pull request changed: its files, and the changes of the chosen one.
final class FilesPopup: NSViewController, NSSplitViewDelegate {
    /// What it is about.
    let id: String
    let list = TreeListView(label: "Changed files")
    let preview: DiffPreview
    private static let listWidth: CGFloat = 300, leastListWidth: CGFloat = 160
    private(set) var files: [ChangedFile] = []
    private var tree = ChangeFolder.empty
    private var closedFolders: Set<String> = []
    /// One list with a field that finds files, instead of folders.
    private let isFlat: Bool
    let filter = QueryField(placeholder: "Filter files\u{2026}")
    private let split = NSSplitView()
    private var isPlaced = false
    private var narrowest: NSLayoutConstraint?
    /// Only for what went wrong.
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    let modes = ModeControl()
    private let load: () async throws -> [ChangedFile]
    private var task: Task<Void, Never>?
    /// The first one if nil.
    private var wanted: String?
    private var wantedLine: Int?

    init(id: String, file: String? = nil, line: Int? = nil, isFlat: Bool = false, preview: DiffPreview, load: @escaping () async throws -> [ChangedFile]) {
        self.id = id
        (wanted, wantedLine) = (file, line)
        self.preview = preview
        self.load = load
        self.isFlat = isFlat
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        problemLabel.textColor = .secondaryLabelColor
        problemLabel.alignment = .center
        problemLabel.isHidden = true
        list.onOpen = { [weak self] row in if let self, let file = files.first(where: { $0.path == row.id }) { preview.show(file) } }
        list.onMove = list.onOpen
        list.onToggle = { [weak self] id in
            guard let self else { return }
            let path = TreeRow.folderPath(id)
            if closedFolders.remove(path) == nil { closedFolders.insert(path) }
            showRows()
        }
        modes.selected = preview.code.mode
        modes.onChoose = { [weak modes, preview] in
            modes?.selected = $0
            preview.code.mode = $0
        }
        preview.code.onChooseMode = { [weak modes] in modes?.onChoose($0) }
        let root = NSView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        addChild(preview.code)
        split.addArrangedSubview(isFlat ? filtered() : list)
        split.addArrangedSubview(preview.code.view)
        split.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        for child in [split, problemLabel] {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: root.topAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            problemLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            problemLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            problemLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -60),
        ])
        narrowest = split.arrangedSubviews[0].widthAnchor.constraint(greaterThanOrEqualToConstant: Self.leastListWidth)
        narrowest?.isActive = true
        view = root
        task = Task { [weak self, load] in
            do {
                let files = try await load()
                guard !Task.isCancelled, let self else { return }
                show(files)
            } catch {
                guard !Task.isCancelled else { return }
                self?.problemLabel.stringValue = (error as? GitError)?.message ?? error.localizedDescription
                self?.problemLabel.isHidden = false
            }
        }
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        splitView.grabArea(of: drawnRect)
    }

    private func filtered() -> NSView {
        filter.onChange = { [weak self] _ in self?.showRows() }
        filter.onCommand = { [weak self] command in
            guard let self else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
                if let row = list.rows.first(where: { !$0.isFolder }) { choose(row.id) }
                list.focus()
            case #selector(NSResponder.cancelOperation(_:)):
                filter.stringValue = ""
                showRows()
                list.focus()
            default: return false
            }
            return true
        }
        let holder = NSView()
        for child in [filter, list] {
            child.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(child)
        }
        NSLayoutConstraint.activate([
            filter.topAnchor.constraint(equalTo: holder.topAnchor, constant: 4),
            filter.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 12),
            filter.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -10),
            list.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        return holder
    }

    func focus() { list.focus() }

    /// To the next change, also in the next file.
    func step(_ direction: ChangeNavigation.Direction) {
        if !preview.code.step(direction) { stepFile(direction, arriving: direction == .next ? .first : .last) }
    }

    func stepFile(_ direction: ChangeNavigation.Direction, arriving: CodeViewController.Arrival? = nil) {
        let paths = ordered.map(\.path), current = preview.file.flatMap { paths.firstIndex(of: $0.path) }
        guard let index = ChangeNavigation.fileStep(from: current, count: paths.count, direction: direction) else { return NSSound.beep() }
        if let arriving { preview.code.expectArrival(at: arriving, in: ordered[index]) }
        choose(paths[index])
    }

    private var ordered: [ChangedFile] { isFlat ? files : tree.allFiles }

    private func show(_ files: [ChangedFile]) {
        self.files = files
        tree = .tree(of: files)
        showRows()
        choose(wanted ?? ordered.first?.path, line: wantedLine)
    }

    private func showRows() {
        if isFlat {
            let query = filter.stringValue.trimmingCharacters(in: .whitespaces)
            return list.show(files.filter { query.isEmpty || $0.path.localizedStandardContains(query) }.map { TreeRow($0, depth: 0, showsFolder: true) })
        }
        func rows(_ folder: ChangeFolder, _ depth: Int) -> [TreeRow] {
            folder.folders.flatMap { inner in
                let isOpen = !closedFolders.contains(inner.path)
                return [TreeRow(inner, depth: depth, isOpen: isOpen)] + (isOpen ? rows(inner, depth + 1) : [])
            } + folder.files.map { TreeRow($0, depth: depth) }
        }
        list.show(rows(tree, 0))
    }

    /// The width of the list is the user's once it is on screen.
    override func viewDidLayout() {
        super.viewDidLayout()
        guard !isPlaced, view.window != nil, view.bounds.width > Self.listWidth else { return }
        // Beside the chat the page can be narrow: the code needs the room more.
        let width = min(Self.listWidth, max(Self.leastListWidth, (view.bounds.width * 0.35).rounded()))
        isPlaced = true
        // Not during layout. The split view keeps a position only if it is set while the list has that width.
        DispatchQueue.main.async { [split, narrowest] in
            narrowest?.constant = width
            split.layoutSubtreeIfNeeded()
            split.setPosition(width, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
            narrowest?.constant = Self.leastListWidth
        }
    }

    /// `line`: from 1.
    func choose(_ path: String?, line: Int? = nil) {
        (wanted, wantedLine) = (path, line)
        guard let file = files.first(where: { $0.path == path }) else { return }
        closedFolders = closedFolders.filter { !file.path.hasPrefix($0 + "/") }
        if isFlat, !file.path.localizedStandardContains(filter.stringValue) { filter.stringValue = "" }
        showRows()
        list.select(file.path, revealing: true)
        preview.show(file, line: line)
    }

    func stop() {
        task?.cancel()
        preview.stop()
    }
}
