import AppKit

/// Shown when no project is open: the recent projects, and a way to open another folder.
final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    let list = FilterListView(twoLines: true, label: "Recent projects")
    let openButton = NSButton(title: "Open Folder\u{2026}", target: nil, action: nil), groupButton = NSButton(title: "New Group\u{2026}", target: nil, action: nil)
    private var readAgain: () -> Void = {}
    var onOpen: ([URL]) -> Void = { _ in }
    var onOpenFolder: () -> Void = {}
    var onClose: () -> Void = {}
    private let recent: RecentProjects

    init(recent: RecentProjects) {
        self.recent = recent
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Welcome to VibeDiff"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 420, height: 300)
        super.init(window: window)
        window.delegate = self
        window.contentView = layOut()
        window.setContentSize(NSSize(width: 560, height: 480))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func layOut() -> NSView {
        let content = FolderDropView()
        content.onDrop = { [weak self] in self?.onOpen($0) }
        let heading = NSTextField(labelWithString: "Recent Projects")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let hint = NSTextField(labelWithString: "Type a name or a group, or drop a folder here")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        list.marksOnlyPointed = true
        list.emptyText = "No recent projects. Open a folder that holds a git repository."
        list.onChoose = { [weak self] row in self?.onOpen([URL(fileURLWithPath: row.id, isDirectory: true)]) }
        openButton.target = self
        openButton.action = #selector(openFolder(_:))
        groupButton.target = self
        groupButton.action = #selector(newGroup(_:))
        groupButton.toolTip = "Put projects together. Right-click a group or a project to change it."
        for button in [openButton, groupButton] {
            button.bezelStyle = .rounded
            // The list keeps the keyboard.
            button.refusesFirstResponder = true
        }
        let line = NSBox()
        line.boxType = .separator
        for view in [heading, hint, openButton, groupButton, line, list] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            hint.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 2),
            hint.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: groupButton.leadingAnchor, constant: -12),
            groupButton.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -8),
            groupButton.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            openButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            openButton.centerYAnchor.constraint(equalTo: heading.bottomAnchor),
            line.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 12),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            list.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            list.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        return content
    }

    override func showWindow(_ sender: Any?) {
        readAgain = RecentList.connect(list, to: recent, showsDetails: true) { [weak self] in self?.window }
        super.showWindow(sender)
        window?.makeFirstResponder(list)
    }

    @objc private func newGroup(_ sender: Any?) { GroupSheet.open(nil, in: recent, over: window) { [weak self] in self?.readAgain() } }
    @objc private func openFolder(_ sender: Any?) { onOpenFolder() }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        onClose()
    }
}

/// Takes folders dropped anywhere on the window.
final class FolderDropView: NSView {
    var onDrop: ([URL]) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func folders(_ pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.folders(sender.draggingPasteboard).isEmpty ? [] : .generic
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let folders = Self.folders(sender.draggingPasteboard)
        guard !folders.isEmpty else { return false }
        onDrop(folders)
        return true
    }
}
