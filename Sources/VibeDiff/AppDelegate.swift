import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controllers: [String: ProjectWindowController] = [:]
    private let recentMenu = NSMenu(title: "Open Recent")
    private static let recentMenuLength = 10
    let recent: RecentProjects
    private(set) var welcome: WelcomeWindowController?

    private let storage: KeyValueStorage
    private let monitor = AccountMonitor(isAutomatic: true)
    private let reviews: ReviewMonitors
    private let accounts: ClaudeAccounts

    init(storage: KeyValueStorage) {
        self.storage = storage
        accounts = ClaudeAccounts(storage: storage)
        recent = RecentProjects(storage: storage)
        reviews = .live(storage: storage)
        super.init()
        accounts.find()
    }

    /// Before the folders the app is launched with are opened, which would already start the list.
    func applicationWillFinishLaunching(_ notification: Notification) {
        recent.importOnce(NSDocumentController.shared.recentDocumentURLs)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        recentMenu.delegate = self
        NSApp.mainMenu = MainMenu.make(recent: recentMenu)
        NSApp.activate()
        // An open event from Finder or `open -a` arrives around launch; wait for it before showing the welcome window.
        DispatchQueue.main.async { [self] in
            if controllers.isEmpty { showWelcome(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome(nil) }
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = controllers.values.filter { $0.hasRunningCommand || $0.runner.isRunning }.count
        guard busy > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit VibeDiff?"
        alert.informativeText = "Claude, a command or a script is still working in \(busy) \(busy == 1 ? "window" : "windows"). Quitting stops it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessTeardown.finishAll(including: controllers.values.flatMap { $0.shutdown() })
    }

    @objc func showWelcome(_ sender: Any?) {
        let shown = welcome ?? WelcomeWindowController(recent: recent)
        shown.onOpen = { [weak self] urls in urls.forEach { self?.open($0) } }
        shown.onOpenFolder = { [weak self] in self?.showOpenPanel() }
        shown.onClose = { [weak self] in self?.welcome = nil }
        welcome = shown
        shown.showWindow(nil)
    }

    /// ⌘W in a window without tabs, such as the welcome window.
    @objc func closeTab(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }

    @objc func askForDiskAccess(_ sender: Any?) { DiskAccess.ask() }

    @objc func openDocument(_ sender: Any?) { showOpenPanel() }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { open(url) }
    }

    @objc private func clearRecent(_ sender: Any?) {
        recent.clear()
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        for entry in recent.entries.prefix(Self.recentMenuLength) {
            let url = URL(fileURLWithPath: entry.path, isDirectory: true)
            let item = NSMenuItem(title: entry.name, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = entry.path
            menu.addItem(item)
        }
        let hasRecent = !menu.items.isEmpty
        if hasRecent { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = hasRecent
        menu.addItem(clear)
    }

    private func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url) }
    }

    private func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            NSSound.beep()
            return
        }
        let key = RecentProjects.path(url)
        recent.note(url)
        // The system's list is what the Dock menu shows.
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        defer { welcome?.close() }
        if let existing = controllers[key] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        accounts.choose(for: ProjectStore(storage: storage, path: key))
        let controller = ProjectWindowController(folder: url, storage: storage, monitor: monitor, reviews: reviews)
        controller.onClose = { [weak self] _ in self?.controllers[key] = nil }
        controller.recent = recent
        controller.onOpenProject = { [weak self] in self?.open($0) }
        controller.onOpenFolder = { [weak self] in self?.showOpenPanel() }
        controllers[key] = controller
        let others = controllers.values.compactMap(\.window).filter { $0 !== controller.window && $0.isVisible }
        if let front = NSApp.orderedWindows.first(where: { window in others.contains { $0 === window } }) {
            controller.cascade(from: front)
        }
        controller.showWindow(nil)
    }
}
