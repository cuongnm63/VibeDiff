import AppKit
import VibeDiffCore

final class MainSplitViewController: NSSplitViewController {
    static let defaultChangesWidth: CGFloat = 240
    static let defaultTerminalWidth: CGFloat = 480

    let changesItem: NSSplitViewItem
    let codeItem: NSSplitViewItem
    let terminalItem: NSSplitViewItem
    private let store: WindowLayoutStore
    private var persists = false
    private var observations: [NSKeyValueObservation] = []

    init(changes: NSViewController, code: NSViewController, terminal: NSViewController, store: WindowLayoutStore) {
        self.store = store
        changesItem = NSSplitViewItem(viewController: changes)
        codeItem = NSSplitViewItem(viewController: code)
        terminalItem = NSSplitViewItem(viewController: terminal)
        super.init(nibName: nil, bundle: nil)

        changesItem.minimumThickness = 160
        changesItem.canCollapse = true
        changesItem.holdingPriority = NSLayoutConstraint.Priority(260)
        codeItem.minimumThickness = 300
        codeItem.canCollapse = false
        terminalItem.minimumThickness = 280
        terminalItem.canCollapse = true
        terminalItem.holdingPriority = NSLayoutConstraint.Priority(260)

        addSplitViewItem(changesItem)
        addSplitViewItem(codeItem)
        addSplitViewItem(terminalItem)
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        observations = [changesItem, terminalItem].map { item in
            item.observe(\.isCollapsed) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.saveCollapsed() }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Call once the view has its final size; afterwards changes are saved.
    func restoreLayout() {
        let total = splitView.bounds.width
        let thickness = splitView.dividerThickness
        splitView.setPosition(store.changesWidth ?? Self.defaultChangesWidth, ofDividerAt: 0)
        splitView.setPosition(total - (store.terminalWidth ?? Self.defaultTerminalWidth) - thickness, ofDividerAt: 1)
        splitView.layoutSubtreeIfNeeded()
        changesItem.isCollapsed = store.changesCollapsed
        terminalItem.isCollapsed = store.terminalCollapsed
        persists = true
    }

    func toggle(_ item: NSSplitViewItem) {
        item.animator().isCollapsed = !item.isCollapsed
    }

    private func saveCollapsed() {
        guard persists else { return }
        store.changesCollapsed = changesItem.isCollapsed
        store.terminalCollapsed = terminalItem.isCollapsed
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard persists else { return }
        // A width below the minimum is a collapse animation in flight.
        let changes = changesItem.viewController.view.frame.width
        if !changesItem.isCollapsed, changes >= changesItem.minimumThickness { store.changesWidth = changes }
        let terminal = terminalItem.viewController.view.frame.width
        if !terminalItem.isCollapsed, terminal >= terminalItem.minimumThickness { store.terminalWidth = terminal }
    }
}

final class ProjectWindowController: NSWindowController, NSWindowDelegate {
    let folder: URL
    var onClose: ((ProjectWindowController) -> Void)?
    let terminal: TerminalViewController
    let split: MainSplitViewController
    let model: ProjectModel
    let changes: ChangesViewController
    let code: CodeViewController
    private let store: WindowLayoutStore
    private var persistsFrame = false

    var hasRunningCommand: Bool { terminal.hasRunningCommand }

    init(folder: URL, startupCommand: String? = "claude", storage: KeyValueStorage = UserDefaults.standard) {
        self.folder = folder
        store = WindowLayoutStore(storage: storage)
        terminal = TerminalViewController(folder: folder, startupCommand: startupCommand)
        model = ProjectModel(folder: folder)
        changes = ChangesViewController(model: model)
        code = CodeViewController(model: model)
        split = MainSplitViewController(
            changes: changes,
            code: code,
            terminal: terminal, store: store)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 900, height: 500)
        window.title = folder.lastPathComponent
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        window.contentViewController = split
        if let saved = store.windowFrame {
            let frame = NSScreen.main.map { window.constrainFrameRect(saved, to: $0) } ?? saved
            window.setFrame(frame, display: false)
        } else {
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.center()
        }
        window.contentView?.layoutSubtreeIfNeeded()
        split.restoreLayout()
        window.contentView?.layoutSubtreeIfNeeded()
        window.delegate = self
        persistsFrame = true
        model.onUpdate = { [weak self] in
            self?.changes.update()
            self?.code.update()
        }
        model.start()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Opens at the saved size, shifted from a window that is already open.
    func cascade(from other: NSWindow) {
        guard let window else { return }
        window.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 24, y: other.frame.maxY - 24))
        if let screen = other.screen ?? NSScreen.main {
            window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
        }
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        terminal.focus()
    }

    @objc func toggleChanges(_ sender: Any?) {
        split.toggle(split.changesItem)
    }

    @objc func toggleTerminal(_ sender: Any?) {
        split.toggle(split.terminalItem)
        if !split.terminalItem.isCollapsed { terminal.focus() }
    }

    func windowDidBecomeKey(_ notification: Notification) { model.retryIfNotOpened() }
    func windowDidResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        if persistsFrame, let frame = window?.frame { store.windowFrame = frame }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard terminal.hasRunningCommand else { return true }
        guard sender.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = "Close this window?"
        alert.informativeText = "A command is still running in the terminal. Closing the window stops it."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { response in
            if response == .alertFirstButtonReturn { sender.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
        if let teardown = terminal.shutdown() { ProcessTeardown.finishLater([teardown]) }
        window?.delegate = nil
        window?.contentViewController = nil
        onClose?(self)
        onClose = nil
    }

    /// Stops the shell without closing the window; used when the app quits.
    func shutdown() -> ProcessTeardown? { terminal.shutdown() }
}
