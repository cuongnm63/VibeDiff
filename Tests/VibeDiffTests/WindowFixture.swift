import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

final class MemoryStorage: KeyValueStorage {
    private var values: [String: Any] = [:]
    func read(_ key: String) -> Any? { values[key] }
    func write(_ value: Any?, _ key: String) { values[key] = value }
}

/// Opens project windows on temporary folders with in-memory layout storage. Never starts the real `claude`.
final class WindowFixture {
    static let noClaude: ClaudeLaunch.Launcher = { _ in .failure(.notFound) }

    let folder: URL
    let storage = MemoryStorage()
    private var controllers: [ProjectWindowController] = []

    init() {
        PrivatePasteboard.install()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibediff-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Most tests look at the changes in one column; the app begins with the whole file.
    var editorMode = DiffMode.unified

    /// Windows begin with the new files listed under Changes.
    var showsUnversioned = false

    var marker: URL { folder.appendingPathComponent("marker") }

    /// For tests of the terminal without a startup command: no terminal is open by default.
    func selectTerminal() {
        WindowLayoutStore(storage: storage).showsTerminal = true
    }

    /// A command also selects Terminal, so that its shell starts with the window.
    @discardableResult
    func open(command: String?, chat: @escaping ClaudeLaunch.Launcher = WindowFixture.noClaude, subfolder: String? = nil, monitor: AccountMonitor = AccountMonitor(),
              reviews: ReviewMonitors = ReviewMonitors(), linear: LinearMonitor = LinearMonitor()) -> ProjectWindowController {
        if command != nil { selectTerminal() }
        if storage.read("VibeDiff.editorMode") == nil { WindowLayoutStore(storage: storage).editorMode = editorMode }
        let opened = subfolder.map { folder.appendingPathComponent($0, isDirectory: true) } ?? folder
        let controller = ProjectWindowController(folder: opened, startupCommand: command, chat: chat, storage: storage, monitor: monitor, reviews: reviews, linear: linear)
        // The app hides them; tests that need new files in the list show them.
        controller.model.showsUnversioned = showsUnversioned
        // Never the user's own skills.
        controller.accounts.home = opened.path
        controller.window?.alphaValue = 0.01
        // While the display sleeps each window animation blocks a thread for good; after 64 of them git cannot run any more.
        controller.window?.animationBehavior = .none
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
/// All suites share the main thread: in a full run a wait of a second can take 18.
func waitUntil(_ seconds: Double = 60, _ condition: () -> Bool) async -> Bool {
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

extension WindowFixture {
    func git(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Test User", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys where key.hasPrefix("GIT_") { environment[key] = nil }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    func write(_ path: String, _ text: String) {
        let url = folder.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Commits `files`, then replaces the line `n` of each text file with "changed n" for the listed lines.
    func makeRepo(lines count: Int = 60, changing changes: [String: [Int]]) {
        git(["init", "-q", "-b", "main"])
        let text = { (changed: [Int]) in (0..<count).map { (changed.contains($0) ? "changed \($0)" : "line \($0)") + "\n" }.joined() }
        for path in changes.keys { write(path, text([])) }
        git(["add", "-A"])
        git(["commit", "-q", "-m", "initial"])
        for (path, changed) in changes { write(path, text(changed)) }
    }
}

/// Tests click with `sendAction`, never `performClick`: its tracking loop can stop the main run loop here,
/// which ends the test process with status 0 and no summary (`make test` checks for the summary).
func click(_ button: NSButton) {
    _ = button.sendAction(button.action, to: button.target)
}

/// Sends keys the way the application does: the window's key equivalents, then the main menu, then the first responder.
@MainActor
struct Keyboard {
    let window: NSWindow
    private let menu: NSMenu
    private let controller: ProjectWindowController

    static let down = "\u{F701}"
    static let up = "\u{F700}"

    init(_ controller: ProjectWindowController) {
        window = controller.window!
        self.controller = controller
        menu = MainMenu.make(recent: NSMenu())
        // A test process cannot become the active application, so there is no key window to find the target through.
        for item in menu.items.compactMap(\.submenu).flatMap(\.items) where item.action.map(Self.isWindowAction) == true {
            item.target = controller
        }
        NSApp.mainMenu = menu
    }

    var modeItems: [NSMenuItem] {
        menu.items.compactMap(\.submenu).flatMap(\.items).filter { $0.action == #selector(ProjectWindowController.chooseMode(_:)) }
    }

    private static func isWindowAction(_ action: Selector) -> Bool {
        ProjectWindowController.instancesRespond(to: action)
    }

    @discardableResult
    func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        // Another suite may have put its own menu up since.
        NSApp.mainMenu = menu
        let isArrow = characters == Self.down || characters == Self.up
        let flags = isArrow ? modifiers.union([.numericPad, .function]) : modifiers
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: modifiers.contains(.command) ? characters.lowercased() : characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        if window.performKeyEquivalent(with: event) { return true }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        window.firstResponder?.keyDown(with: event)
        return false
    }

    func find() { press("f", code: 3, .command) }
    func findNext() { press("g", code: 5, .command) }
    func findPrevious() { press("G", code: 5, [.command, .shift]) }
    func searchProject() { press("F", code: 3, [.command, .shift]) }
    func enter() { press("\r", code: 36, []) }
    func escape() { press("\u{1B}", code: 53, []) }
    func arrowDown() { press(Self.down, code: 125, []) }
    func arrowUp() { press(Self.up, code: 126, []) }

    /// Replaces what is selected in the field that has the keyboard, as typing does.
    func type(_ text: String) {
        (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func optionDown() { press(Self.down, code: 125, .option) }
    func optionUp() { press(Self.up, code: 126, .option) }
    func nextFile() { press("]", code: 30, .command) }
    func previousFile() { press("[", code: 33, .command) }
    /// Those at the bottom have no key: 4 is the terminal and 5 the git log.
    func show(_ pane: Int) {
        switch pane {
        case 4: controller.showTerminal(nil)
        case 5: controller.showGitLogItem(nil)
        default: press("\(pane)", code: [1: 18, 2: 19, 3: 20, 7: 26, 8: 28][pane]!, .command)
        }
    }
}

/// An empty one, so that nothing goes to the login keychain.
func makeKeychain(_ path: String) throws {
    let process = try Process.run(URL(fileURLWithPath: "/usr/bin/security"), arguments: ["create-keychain", "-p", "test", path])
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}
