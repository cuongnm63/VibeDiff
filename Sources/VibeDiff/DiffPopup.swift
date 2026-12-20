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

    func show(_ new: ChangedFile) {
        code.loadViewIfNeeded()
        task?.cancel()
        if new.id != file?.id { code.update() }
        file = new
        code.apply(selection: new, loaded: nil, hasChanges: true)
        task = Task { [weak self, load] in
            let loaded: LoadedFile
            do { loaded = try await load(new) } catch { loaded = .message((error as? GitError)?.message ?? error.localizedDescription) }
            guard !Task.isCancelled else { return }
            self?.code.apply(selection: new, loaded: loaded, hasChanges: true)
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
        text.font = .systemFont(ofSize: 11)
        text.textColor = .secondaryLabelColor
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, action) in [(revertButton, #selector(revert(_:))), (cancelButton, #selector(cancel(_:))), (allBox, #selector(checkAll(_:)))] {
            button.target = self
            button.action = action
        }
        revertButton.hasDestructiveAction = true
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
        list.show(files.map { TreeRow(id: $0.path, name: $0.path, mark: FileMark($0), toolTip: $0.path, check: checked.contains($0.path) ? .on : .off, checkLabel: "Revert") })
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
    @objc private func cancel(_ sender: Any?) { onDone(nil) }
}
