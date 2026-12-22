import AppKit
import VibeDiffCore

protocol KeyValueStorage: AnyObject {
    func read(_ key: String) -> Any?
    func write(_ value: Any?, _ key: String)
}

extension UserDefaults: KeyValueStorage {
    func read(_ key: String) -> Any? { object(forKey: key) }
    func write(_ value: Any?, _ key: String) { set(value, forKey: key) }
}

/// Window frame, pane layout, chosen lists and diff mode, shared by all windows under one set of keys.
struct WindowLayoutStore {
    let storage: KeyValueStorage

    var windowFrame: NSRect? {
        get {
            guard let text = storage.read("VibeDiff.windowFrame") as? String else { return nil }
            let frame = NSRectFromString(text)
            return frame.width > 0 && frame.height > 0 ? frame : nil
        }
        nonmutating set { storage.write(newValue.map(NSStringFromRect), "VibeDiff.windowFrame") }
    }

    var changesWidth: CGFloat? {
        get { width("VibeDiff.changesWidth") }
        nonmutating set { storage.write(newValue.map(Double.init), "VibeDiff.changesWidth") }
    }

    /// The left pane while it shows the pull requests.
    var reviewsWidth: CGFloat? {
        get { width("VibeDiff.reviewsWidth") }
        nonmutating set { storage.write(newValue.map(Double.init), "VibeDiff.reviewsWidth") }
    }

    /// The right pane; the keys keep the names from when it held only the terminal.
    var sideWidth: CGFloat? {
        get { width("VibeDiff.terminalWidth") }
        nonmutating set { storage.write(newValue.map(Double.init), "VibeDiff.terminalWidth") }
    }

    var changesCollapsed: Bool {
        get { (storage.read("VibeDiff.changesCollapsed") as? Bool) ?? false }
        nonmutating set { storage.write(newValue, "VibeDiff.changesCollapsed") }
    }

    var sideCollapsed: Bool {
        get { (storage.read("VibeDiff.terminalCollapsed") as? Bool) ?? false }
        nonmutating set { storage.write(newValue, "VibeDiff.terminalCollapsed") }
    }

    var panelHeight: CGFloat? {
        get { width("VibeDiff.panelHeight") }
        nonmutating set { storage.write(newValue.map(Double.init), "VibeDiff.panelHeight") }
    }

    /// Whether a new window opens with a terminal below the code.
    var showsTerminal: Bool {
        get { (storage.read("VibeDiff.showsTerminal") as? Bool) ?? false }
        nonmutating set { storage.write(newValue, "VibeDiff.showsTerminal") }
    }

    /// The npm scripts below the list at the left.
    var showsScripts: Bool {
        get { (storage.read("VibeDiff.showsScripts") as? Bool) ?? true }
        nonmutating set { storage.write(newValue, "VibeDiff.showsScripts") }
    }

    /// Whether to ask for it after switching to a branch with other packages.
    var asksToInstall: Bool {
        get { (storage.read("VibeDiff.asksToInstall") as? Bool) ?? true }
        nonmutating set { storage.write(newValue, "VibeDiff.asksToInstall") }
    }

    /// How much of the left pane they take.
    var scriptsShare: CGFloat {
        get { width("VibeDiff.scriptsShare").map { min($0, 0.9) } ?? 0.3 }
        nonmutating set { storage.write(Double(newValue), "VibeDiff.scriptsShare") }
    }

    var sidebar: SidebarViewController.Content {
        get { (storage.read("VibeDiff.sidebar") as? String).flatMap(SidebarViewController.Content.init) ?? .changes }
        nonmutating set { storage.write(newValue.rawValue, "VibeDiff.sidebar") }
    }

    /// Changes as one list of files instead of a tree of folders.
    var changesAsList: Bool {
        get { (storage.read("VibeDiff.changesAsList") as? Bool) ?? false }
        nonmutating set { storage.write(newValue, "VibeDiff.changesAsList") }
    }

    /// Of the files in the tabs: the whole file, until another one is chosen.
    var editorMode: DiffMode {
        get { (storage.read("VibeDiff.editorMode") as? String).flatMap(DiffMode.init) ?? .full }
        nonmutating set { storage.write(newValue.rawValue, "VibeDiff.editorMode") }
    }

    /// Changes are open below their lines without a click on the mark.
    var opensChanges: Bool {
        get { (storage.read("VibeDiff.opensChanges") as? Bool) ?? false }
        nonmutating set { storage.write(newValue, "VibeDiff.opensChanges") }
    }

    /// Of commits and pull requests.
    var diffMode: DiffMode {
        get { (storage.read("VibeDiff.diffMode") as? String).flatMap(DiffMode.init) ?? .unified }
        nonmutating set { storage.write(newValue.rawValue, "VibeDiff.diffMode") }
    }

    private func width(_ key: String) -> CGFloat? {
        guard let value = storage.read(key) as? Double, value > 0 else { return nil }
        return CGFloat(value)
    }
}
