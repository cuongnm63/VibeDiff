import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controllers: [String: ProjectWindowController] = [:]
    private let recentMenu = NSMenu(title: "Open Recent")

    func applicationDidFinishLaunching(_ notification: Notification) {
        recentMenu.delegate = self
        NSApp.mainMenu = MainMenu.make(recent: recentMenu)
        NSApp.activate()
        // An open event from Finder or `open -a` arrives around launch; wait for it before asking.
        DispatchQueue.main.async { [self] in
            // A window can also open while the panel is up.
            if controllers.isEmpty, !showOpenPanel(), controllers.isEmpty { NSApp.terminate(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showOpenPanel() }
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = controllers.values.filter(\.hasRunningCommand).count
        guard busy > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit VibeDiff?"
        alert.informativeText = "Claude or a command is still working in \(busy) \(busy == 1 ? "window" : "windows"). Quitting stops it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessTeardown.finishAll(including: controllers.values.flatMap { [$0.shutdown()].compactMap { $0 } + $0.shutdownChat() })
    }

    @objc func openDocument(_ sender: Any?) { showOpenPanel() }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { open(url) }
    }

    @objc private func clearRecent(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        for url in NSDocumentController.shared.recentDocumentURLs {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
        let hasRecent = !menu.items.isEmpty
        if hasRecent { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = hasRecent
        menu.addItem(clear)
    }

    /// Returns whether the user chose at least one folder.
    @discardableResult
    private func showOpenPanel() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        NSApp.activate()
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return false }
        for url in panel.urls { open(url) }
        return true
    }

    private func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            NSSound.beep()
            return
        }
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let existing = controllers[key] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = ProjectWindowController(folder: url)
        controller.onClose = { [weak self] _ in self?.controllers[key] = nil }
        controllers[key] = controller
        let others = controllers.values.compactMap(\.window).filter { $0 !== controller.window && $0.isVisible }
        if let front = NSApp.orderedWindows.first(where: { window in others.contains { $0 === window } }) {
            controller.cascade(from: front)
        }
        controller.showWindow(nil)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
}
