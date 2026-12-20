import AppKit

/// Full Disk Access, which only the user can give, in System Settings. With it macOS asks no more about single folders.
enum DiskAccess {
    /// This file can be opened only with it. Nothing is read; the try also puts the app into the list of System Settings.
    static var isGranted: Bool {
        let descriptor = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY | O_CLOEXEC)
        if descriptor >= 0 { close(descriptor) }
        return descriptor >= 0
    }

    private static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    static func ask() {
        let alert = NSAlert(), isGranted = isGranted
        alert.messageText = isGranted ? "VibeDiff has Full Disk Access" : "Open projects without being asked"
        alert.informativeText = isGranted
            ? "macOS does not ask about folders. You can take it back in System Settings."
            : "macOS asks before an app reads your Desktop, Documents or another protected folder. Turn on VibeDiff under Full Disk Access, and it asks no more. The terminals, the scripts and Claude Code inside VibeDiff then have this access too.\n\nmacOS asks to open VibeDiff again afterwards."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(settings) }
    }
}
