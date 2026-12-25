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
    private let linear: LinearMonitor
    private let accounts: ClaudeAccounts
    private let openProjects: OpenProjects
    /// The last window was closed: nothing is left to ask about.
    private var quitsWithoutAsking = false
    private var hasOpenedAgain = false
    /// macOS closes the windows itself then, which is not the user closing them.
    private var isTerminating = false
    var quit: () -> Void = { NSApp.terminate(nil) }
    /// Tests have windows of their own.
    lazy var makeController: (URL) -> ProjectWindowController = { [unowned self] in
        let controller = ProjectWindowController(folder: $0, storage: storage, monitor: monitor, reviews: reviews, linear: linear)
        controller.fetchesQuietly = true
        return controller
    }

    init(storage: KeyValueStorage, accounts: ClaudeAccounts? = nil) {
        self.storage = storage
        self.accounts = accounts ?? ClaudeAccounts(storage: storage)
        openProjects = OpenProjects(storage: storage)
        recent = RecentProjects(storage: storage)
        reviews = .live(storage: storage)
        linear = .live(storage: storage)
        super.init()
        self.accounts.find()
    }

    /// Before the folders the app is launched with are opened, which would already start the list.
    func applicationWillFinishLaunching(_ notification: Notification) {
        recent.importOnce(NSDocumentController.shared.recentDocumentURLs)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A key that is held down repeats, instead of offering accents.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        recentMenu.delegate = self
        NSApp.mainMenu = MainMenu.make(recent: recentMenu)
        Shortcuts.shared.storage = storage
        NSApp.activate()
        // An open event from Finder or `open -a` arrives around launch; wait for it before showing anything else.
        DispatchQueue.main.async { [self] in Task { await openAgain() } }
    }

    /// The windows that were open when the app was quit, below one that was asked for now; without any, the welcome window.
    func openAgain() async {
        let given = controllers.values.compactMap(\.window), paths = openProjects.paths.filter { controllers[$0] == nil }
        let missing = await RecentProjects.missing(paths)
        missing.forEach(openProjects.closed)
        defer { hasOpenedAgain = true }
        for path in paths where !missing.contains(path) { open(URL(fileURLWithPath: path, isDirectory: true)) }
        given.forEach { $0.makeKeyAndOrderFront(nil) }
        if controllers.isEmpty { showWelcome(nil) }
        showTutorialOnce()
    }

    // MARK: Tutorial and shortcuts

    private static let tutorialKey = "VibeDiff.tutorialShown"
    private(set) var tutorial: Tutorial?
    private(set) var shortcuts: ShortcutsWindowController?

    /// With the first project, for someone who has not seen it.
    private func showTutorialOnce() {
        guard !controllers.isEmpty, storage.read(Self.tutorialKey) == nil else { return }
        showTutorial(nil)
    }

    @objc func showTutorial(_ sender: Any?) {
        guard let front = frontController else { return NSSound.beep() }
        storage.write(true, Self.tutorialKey)
        tutorial?.close()
        front.window?.makeKeyAndOrderFront(nil)
        let tutorial = Tutorial(front)
        tutorial.onClose = { [weak self] in self?.tutorial = nil }
        self.tutorial = tutorial
        tutorial.start()
    }

    private var frontController: ProjectWindowController? {
        let windows = NSApp.orderedWindows
        return controllers.values.min { a, b in (a.window.flatMap(windows.firstIndex) ?? .max) < (b.window.flatMap(windows.firstIndex) ?? .max) }
    }

    @objc func showShortcuts(_ sender: Any?) {
        let shortcuts = shortcuts ?? ShortcutsWindowController()
        self.shortcuts = shortcuts
        shortcuts.showWindow(nil)
        shortcuts.window?.makeKeyAndOrderFront(nil)
    }

    /// The welcome window comes first; closing that one quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome(nil) }
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = controllers.values.filter { $0.hasRunningCommand || $0.runner.isRunning }.count
        // Logging out or restarting the Mac waits for no question that is only about habit.
        let isSystem = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        guard busy > 0 || !quitsWithoutAsking && !isSystem else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit VibeDiff?"
        alert.informativeText = busy > 0
            ? "Claude, a command or a script is still working in \(busy) \(busy == 1 ? "window" : "windows"). Quitting stops it."
            : controllers.isEmpty ? "" : "\(controllers.count == 1 ? "The open window comes" : "The \(controllers.count) open windows come") back the next time."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        ProcessTeardown.finishAll(including: controllers.values.flatMap { $0.shutdown() })
    }

    @objc func showWelcome(_ sender: Any?) {
        let shown = welcome ?? WelcomeWindowController(recent: recent)
        shown.onOpen = { [weak self] urls in urls.forEach { self?.open($0) } }
        shown.onOpenFolder = { [weak self] in self?.showOpenPanel() }
        shown.onClose = { [weak self] in
            guard let self else { return }
            welcome = nil
            guard controllers.isEmpty, !isTerminating else { return }
            quitsWithoutAsking = true
            quit()
        }
        welcome = shown
        shown.showWindow(nil)
    }

    /// ⇧⌘W in a window without tabs, such as the welcome window.
    @objc func closeTab(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }

    /// ⌘W where no code has the keyboard: it closes a window that shows no project.
    @objc func extendSelection(_ sender: Any?) {
        guard let key = NSApp.keyWindow, !(key.windowController is ProjectWindowController) else { return NSSound.beep() }
        key.performClose(sender)
    }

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

    func open(_ url: URL) {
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
        let hadFrame = ProjectStore(storage: storage, path: key).windowFrame != nil
        let controller = makeController(url)
        openProjects.opened(key)
        controller.onKey = { [openProjects] in openProjects.opened(key) }
        controller.onClose = { [weak self] _ in
            guard let self, !isTerminating else { return }
            controllers[key] = nil
            openProjects.closed(key)
            if controllers.isEmpty { showWelcome(nil) }
        }
        controller.recent = recent
        controller.onOpenProject = { [weak self] in self?.open($0) }
        controller.onHelp = { [weak self] in self?.showTutorial(nil) }
        controller.onOpenFolder = { [weak self] in self?.showOpenPanel() }
        controllers[key] = controller
        let others = controllers.values.compactMap(\.window).filter { $0 !== controller.window && $0.isVisible }
        if !hadFrame, let front = NSApp.orderedWindows.first(where: { window in others.contains { $0 === window } }) {
            controller.cascade(from: front)
        }
        controller.showWindow(nil)
        if hasOpenedAgain { showTutorialOnce() }
    }
}
