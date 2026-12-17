import AppKit

final class MainSplitViewController: NSSplitViewController {
    static let autosaveName = "VibeDiff.MainSplit"
    static let changesWidth: CGFloat = 240
    static let terminalWidth: CGFloat = 480

    let changesItem: NSSplitViewItem
    let codeItem: NSSplitViewItem
    let terminalItem: NSSplitViewItem

    init(changes: NSViewController, code: NSViewController, terminal: NSViewController) {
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
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var hasSavedLayout: Bool {
        UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(Self.autosaveName)") != nil
    }

    func applyDefaultWidths() {
        let total = splitView.bounds.width
        let thickness = splitView.dividerThickness
        splitView.setPosition(Self.changesWidth, ofDividerAt: 0)
        splitView.setPosition(total - Self.terminalWidth - thickness, ofDividerAt: 1)
    }

    func toggle(_ item: NSSplitViewItem) {
        item.animator().isCollapsed.toggle()
    }
}

final class ProjectWindowController: NSWindowController, NSWindowDelegate {
    private static let frameName = "VibeDiff.Window"

    let folder: URL
    var onClose: ((ProjectWindowController) -> Void)?
    private let terminal: TerminalViewController
    private let split: MainSplitViewController

    var hasRunningCommand: Bool { terminal.hasRunningCommand }

    init(folder: URL) {
        self.folder = folder
        terminal = TerminalViewController(folder: folder)
        split = MainSplitViewController(
            changes: PlaceholderViewController(text: "Changes"),
            code: PlaceholderViewController(text: "Code"),
            terminal: terminal)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 900, height: 500)
        window.title = folder.lastPathComponent
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        window.delegate = self
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1440, height: 900))
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
        let hadSavedLayout = split.hasSavedLayout
        split.splitView.autosaveName = MainSplitViewController.autosaveName
        window.contentView?.layoutSubtreeIfNeeded()
        if !hadSavedLayout { split.applyDefaultWidths() }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard terminal.hasRunningCommand else { return true }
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
        terminal.shutdown()
        window?.delegate = nil
        window?.contentViewController = nil
        onClose?(self)
        onClose = nil
    }

    /// Stops the shell without closing the window; used when the app quits.
    func shutdown() { terminal.shutdown() }
}
