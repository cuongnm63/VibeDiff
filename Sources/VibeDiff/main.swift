import AppKit
import VibeDiffCore

let app = NSApplication.shared
let delegate = AppDelegate(storage: SettingsDatabase.shared())
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
