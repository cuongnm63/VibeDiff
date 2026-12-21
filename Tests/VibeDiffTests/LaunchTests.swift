import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct LaunchTests {
    private final class Probe {
        let fixture = WindowFixture()
        let home: TemporaryFolder
        var delegate: AppDelegate
        var quits = 0
        var windows: [ProjectWindowController] = []

        init() throws {
            home = try TemporaryFolder()
            let accounts = ClaudeAccounts(storage: fixture.storage)
            accounts.home = home.url.path
            delegate = AppDelegate(storage: fixture.storage, accounts: accounts)
            connect()
        }

        /// As after a new launch.
        func launchAgain() {
            let accounts = ClaudeAccounts(storage: fixture.storage)
            accounts.home = home.url.path
            windows = []
            delegate = AppDelegate(storage: fixture.storage, accounts: accounts)
            connect()
        }

        private func connect() {
            delegate.quit = { [unowned self] in quits += 1 }
            delegate.makeController = { [unowned self] url in
                let controller = fixture.open(command: nil, subfolder: url.lastPathComponent)
                windows.append(controller)
                return controller
            }
        }

        func folder(_ name: String) throws -> URL {
            let url = fixture.folder.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    @Test func theWindowsComeBack() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        for name in ["one", "two", "three"] { probe.delegate.open(try probe.folder(name)) }
        #expect(probe.windows.count == 3 && probe.delegate.welcome == nil)
        probe.windows[1].window?.close()
        #expect(probe.delegate.welcome == nil && probe.quits == 0)
        let frame = NSRect(x: 80, y: 90, width: 1000, height: 600)
        probe.windows[0].window?.setFrame(frame, display: false)
        let kept = try #require(probe.windows[0].window?.frame)
        // The last one that had the keyboard is in front.
        probe.windows[0].windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))

        probe.launchAgain()
        await probe.delegate.openAgain()
        #expect(probe.windows.map(\.folder.lastPathComponent) == ["three", "one"] && probe.delegate.welcome == nil)
        #expect(probe.windows[1].window?.frame == kept && probe.windows[0].window?.frame != kept)
    }

    @Test func quittingClosesTheWindowsButKeepsThem() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        for name in ["one", "two"] { probe.delegate.open(try probe.folder(name)) }
        // The order in which macOS does it.
        probe.delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        for window in probe.windows { window.window?.close() }
        #expect(probe.delegate.welcome == nil && probe.quits == 0)

        probe.launchAgain()
        await probe.delegate.openAgain()
        #expect(probe.windows.map(\.folder.lastPathComponent) == ["one", "two"])
    }

    @Test func withoutAWindowTheWelcomeComesAndThenTheEnd() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        let one = try probe.folder("one")
        probe.delegate.open(one)
        probe.windows[0].window?.close()
        let welcome = try #require(probe.delegate.welcome)
        welcome.window?.animationBehavior = .none
        #expect(welcome.window?.isVisible == true && probe.quits == 0)
        // A project from there takes its place.
        probe.delegate.open(one)
        #expect(probe.delegate.welcome == nil && probe.quits == 0)
        probe.windows[1].window?.close()
        probe.delegate.welcome?.window?.close()
        #expect(probe.quits == 1 && probe.delegate.welcome == nil)
        #expect(probe.delegate.applicationShouldTerminate(NSApp) == .terminateNow)

        probe.launchAgain()
        await probe.delegate.openAgain()
        #expect(probe.windows.isEmpty && probe.delegate.welcome != nil)
        probe.delegate.welcome?.window?.close()
    }

    @Test func aFolderThatIsGoneIsForgotten() async throws {
        let probe = try Probe()
        defer { probe.fixture.tearDown() }
        OpenProjects(storage: probe.fixture.storage).opened("/no-such-folder/shop")
        await probe.delegate.openAgain()
        #expect(probe.windows.isEmpty && probe.delegate.welcome != nil && OpenProjects(storage: probe.fixture.storage).paths.isEmpty)
        probe.delegate.welcome?.window?.close()
    }
}
