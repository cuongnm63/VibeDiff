import AppKit
import Foundation
@testable import VibeDiff

final class MemoryStorage: KeyValueStorage {
    private var values: [String: Any] = [:]
    func read(_ key: String) -> Any? { values[key] }
    func write(_ value: Any?, _ key: String) { values[key] = value }
}

/// Opens project windows on temporary folders with in-memory layout storage. Never starts `claude`.
final class WindowFixture {
    let folder: URL
    let storage = MemoryStorage()
    private var controllers: [ProjectWindowController] = []

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibediff-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    var marker: URL { folder.appendingPathComponent("marker") }

    @discardableResult
    func open(command: String?) -> ProjectWindowController {
        let controller = ProjectWindowController(folder: folder, startupCommand: command, storage: storage)
        controller.window?.alphaValue = 0.01
        controller.window?.ignoresMouseEvents = true
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
        controllers.append(controller)
        return controller
    }

    func forget(_ controller: ProjectWindowController) {
        controllers.removeAll { $0 === controller }
    }

    func tearDown() {
        for controller in controllers {
            if let sheet = controller.window?.attachedSheet {
                controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn)
            }
            controller.window?.close()
        }
        controllers = []
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Waits, yielding the main actor so its queued work runs, until the condition holds; false on timeout.
func waitUntil(_ seconds: Double = 15, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// Waits a fixed time, to show that something does not happen.
func pump(_ seconds: Double) async {
    try? await Task.sleep(for: .seconds(seconds))
}

func shellStarted(_ controller: ProjectWindowController) -> Bool {
    (controller.terminal.terminalView?.process.shellPid ?? 0) > 1
}

/// Counts live (not zombie) processes through `ps`, independent of the app's own checks.
func liveProcesses(group: pid_t? = nil, pid: pid_t? = nil) -> Int {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-axo", "pid=,pgid=,stat="]
    let pipe = Pipe()
    task.standardOutput = pipe
    try? task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").filter { line in
        let fields = line.split(separator: " ")
        guard fields.count == 3, !fields[2].hasPrefix("Z") else { return false }
        return (group != nil && Int32(fields[1]) == group) || (pid != nil && Int32(fields[0]) == pid)
    }.count
}
