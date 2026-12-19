import AppKit
import Foundation
import os
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// Measurements of the chat with the design's long conversation, and the README pictures. They run only with
/// VIBEDIFF_CHECK_CHAT=1, best in release; results go to VIBEDIFF_CHECK_OUT. Not part of the normal run.
@Suite(.serialized) @MainActor
struct ChatChecks {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_CHAT"] == "1"
    nonisolated static let out = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_OUT"] ?? NSTemporaryDirectory()
    nonisolated static let turns = Int(ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_TURNS"] ?? "") ?? 200
    /// "streaming", "history" or both, comma-separated.
    nonisolated static let phases = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_PHASES"] ?? "streaming,history"

    @Test(.enabled(if: enabled)) func longConversation() async throws {
        // An app's main thread runs at this class; the test runner's does not unless asked.
        let runnerClass = qos_class_self()
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        defer { pthread_set_qos_class_self_np(runnerClass, 0) }
        var report = Report()

        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        makeRepo(fixture)
        let config = try TemporaryFolder()
        let fakes = try TemporaryFolder()
        let live = fakes.url.appendingPathComponent("live", isDirectory: true)
        let folderOnDisk = try #require(TranscriptHistory.pathOnDisk(fixture.folder))
        let projects = config.url.appendingPathComponent("projects/\(TranscriptHistory.folderName(for: folderOnDisk))", isDirectory: true)
        let transcriptFile = projects.appendingPathComponent(LongConversation.sessionID + ".jsonl")
        // Made here, but no part of the app: its memory goes back to the system before anything is measured.
        try autoreleasepool {
            _ = try LongConversation.fakeClaude(turns: Self.turns).install(in: live)
            try relocate(live, to: fixture.folder.path)
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
            try LongConversation.transcript(turns: Self.turns, cwd: URL(fileURLWithPath: folderOnDisk)).write(to: transcriptFile)
        }
        malloc_zone_pressure_relief(nil, 0)
        report.add("footprint before the first window", footprint())

        if Self.phases.contains("streaming") {
            try await streaming(fixture, claude: live, config: config.url, report: &report)
            // The closed window's memory goes back to the system before the next part.
            await pump(2)
            report.add("footprint after closing that window", footprint())
        }
        if Self.phases.contains("history") {
            try await history(fixture, fakes: fakes.url, config: config.url, transcript: transcriptFile, report: &report)
        }

        try report.text.write(toFile: Self.out + "/chat-report.txt", atomically: true, encoding: .utf8)
        print(report.text)
    }

    /// The long conversation streamed by the fake, one turn at a time, frames from a 60 Hz timer in place of the display link.
    private func streaming(_ fixture: WindowFixture, claude live: URL, config: URL, report: inout Report) async throws {
        let controller = open(fixture, claude: live, config: config)
        let session = controller.chat.session
        #expect(await waitUntil { session.state == .running })
        let deltas = DeltaClock(session)
        let frames = FrameStandIn(controller)
        let streamingBeat = Heartbeat()
        let started = ContinuousClock.now
        for turn in 1...Self.turns {
            #expect(session.send(LongConversation.message(turn)))
            guard await waitUntil(60, { footers(session) == turn }) else {
                Issue.record("turn \(turn) did not finish")
                break
            }
        }
        let streamingBlock = streamingBeat.stop()
        _ = await waitUntil { !controller.chat.textView.hasWaitingItems }
        frames.stop()
        deltas.stop()
        report.add("streamed \(Self.turns) turns in \(seconds(.now - started)) s; window \(size(controller.window!.frame.size)), "
                   + "chat \(size(controller.chat.view.frame.size)), backing scale \(controller.window!.backingScaleFactor)")
        report.add("delta latency, reader thread to the end of the frame that drew it, all \(frames.latencies.count) deltas",
                   summary(frames.latencies))
        report.add("the same, last 1,000 deltas", summary(Array(frames.latencies.suffix(1_000))))
        report.add("deltas drawn by the first frame that started after they were read",
                   String(format: "%.1f%%", 100 * Double(frames.latencies.count - frames.late) / Double(max(1, frames.latencies.count))))
        report.add("frames with work while streaming (frame work + display)", summary(frames.frames))
        report.add("the same, the chat's own frame work (apply)", summary(frames.applies))
        report.add("the same, layout and drawing (displayIfNeeded)", summary(frames.displays))
        report.add("the same, layer commit (CATransaction.flush)", summary(frames.commits))
        report.add("longest main-thread block while streaming", "\(milliseconds(streamingBlock)) ms")
        report.add("footprint after streaming", footprint())
        details("streamed")
        try await measureScrollingAndMemory(controller, name: "streamed", report: &report)
        controller.showTerminal(nil)
        _ = await waitUntil { shellStarted(controller) }
        await pump(1)
        report.add("footprint with the terminal started as well (shell \(shellStarted(controller) ? "running" : "not started"))", footprint())
        controller.toggleTerminal(nil)

        let pid = session.processID
        controller.window?.close()
        fixture.forget(controller)
        if let pid { _ = await waitUntil(10) { liveProcesses(pid: pid) == 0 } }
    }

    /// The same conversation as a transcript, loaded through Continue Last Conversation.
    private func history(_ fixture: WindowFixture, fakes: URL, config: URL, transcript: URL, report: inout Report) async throws {
        let transcriptSize = (try FileManager.default.attributesOfItem(atPath: transcript.path)[.size] as? Int) ?? 0
        let resumed = fakes.appendingPathComponent("history", isDirectory: true)
        _ = try FakeClaude(steps: []).install(in: resumed)
        let second = open(fixture, claude: resumed, config: config)
        #expect(await waitUntil { second.chat.session.state == .running })
        await pump(1)
        let loadBeat = Heartbeat()
        let loading = ContinuousClock.now
        second.continueLastConversation(nil)
        // The newest message is put in first, the cut note at the top last.
        let filled = await waitUntil(120) {
            second.chat.textView.string.hasPrefix("Older messages are not shown.") || second.chat.textView.string.hasPrefix("Turn 1: ")
        }
        let fillTime = ContinuousClock.now - loading
        await pump(0.5)
        let loadBlock = loadBeat.stop()
        #expect(filled)
        let shownTurns = second.chat.session.transcript.items.filter { if case .user = $0.content { true } else { false } }.count
        report.add("history: \(transcriptSize / 1_000) KB transcript, \(shownTurns) of \(Self.turns) turns shown, filled in \(seconds(fillTime)) s",
                   "longest main-thread block while loading (heartbeat, layout included) \(milliseconds(loadBlock)) ms")
        report.add("footprint after loading the history", footprint())
        let view = second.chat.textView
        report.add("history: text view \(Int(view.frame.height)) points high, \(view.textStorage?.length ?? 0) characters, "
                   + "\(second.chat.session.transcript.items.count) items")
        details("history")
        try await measureScrollingAndMemory(second, name: "history", report: &report)
        second.window?.close()
        fixture.forget(second)
    }

    /// Scrolls from the top to the bottom, timing each step, then opens 20 tool lines and takes the footprint.
    private func measureScrollingAndMemory(_ controller: ProjectWindowController, name: String, report: inout Report) async throws {
        let window = try #require(controller.window)
        let textView = controller.chat.textView
        let scrollView = try #require(textView.enclosingScrollView)
        let clip = scrollView.contentView
        func scroll(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
        scroll(to: 0)
        window.displayIfNeeded()
        var steps: [Double] = []
        var viewports: [Double] = []
        var y: CGFloat = 0
        while steps.count < 50_000 {
            let bottom = textView.frame.height - clip.bounds.height
            guard y < bottom else { break }
            y = min(y + 60, bottom)
            // As scroll events: what they schedule on the main queue runs between them, each has its own autorelease pool.
            if steps.count % 20 == 0 { await pump(0) }
            autoreleasepool {
                let start = ContinuousClock.now
                scroll(to: y)
                window.displayIfNeeded()
                CATransaction.flush()
                steps.append(milliseconds(.now - start))
                if steps.count % 10 == 0 { viewports.append(viewportTime(textView)) }
            }
        }
        report.add("\(name): scrolling top to bottom in \(steps.count) steps of 60 points to \(Int(textView.frame.height)) points, "
                   + "scroll + layout + display per step", summary(steps))
        report.add("\(name): a whole viewport drawn again (cacheDisplay), every 10th step", summary(viewports))

        let tools = controller.chat.session.transcript.items.filter { if case .tools = $0.content { true } else { false } }
        let chosen = stride(from: 0, to: tools.count, by: max(1, tools.count / 20)).prefix(20).map { tools[$0].id }
        let frames = FrameStandIn(controller)
        for id in chosen { controller.chat.session.toggle(id) }
        _ = await waitUntil { !textView.hasWaitingItems }
        await pump(0.5)
        frames.stop()
        scroll(to: 0)
        window.displayIfNeeded()
        scroll(to: textView.frame.height)
        window.displayIfNeeded()
        await pump(1)
        report.add("\(name): footprint after scrolling and opening \(chosen.count) tool lines", footprint())
        details("\(name)-scrolled")
        // How much of it is memory malloc keeps for reuse; the app gives it back only under memory pressure.
        malloc_zone_pressure_relief(nil, 0)
        report.add("\(name): the same after malloc_zone_pressure_relief", footprint())
    }

    /// Wall time of drawing the visible part of the view again, including the bitmap setup.
    private func viewportTime(_ view: NSView) -> Double {
        let rect = view.visibleRect
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return 0 }
        let start = ContinuousClock.now
        view.cacheDisplay(in: rect, to: rep)
        return milliseconds(.now - start)
    }

    @Test(.enabled(if: enabled)) func closingAWindowMidTurnLeavesNoClaude() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        makeRepo(fixture)
        let config = try TemporaryFolder()
        let fakes = try TemporaryFolder()
        _ = try LongConversation.fakeClaude(turns: 1).install(in: fakes.url)
        let controller = open(fixture, claude: fakes.url, config: config.url)
        let session = controller.chat.session
        #expect(await waitUntil { session.state == .running })
        #expect(session.send(LongConversation.message(1)))
        #expect(await waitUntil { session.transcript.items.contains { if case .text(_, streaming: true) = $0.content { true } else { false } } })
        #expect(session.isBusy)
        controller.window?.close()
        fixture.forget(controller)
        await pump(3)
        let ours = pgrep(fakes.url.path + "/claude -p")
        let any = pgrep("claude -p")
        let line = "3 s after closing a window mid-turn: \(ours.count) fake claude processes of this window, "
            + "\(any.count) processes matching \"claude -p\" in all"
        try line.write(toFile: Self.out + "/chat-close.txt", atomically: true, encoding: .utf8)
        print(line)
        #expect(ours.isEmpty)
    }

    /// The fake the real app is started with: its answer to `initialize` is followed by turns of the long conversation,
    /// which the app shows as turns Claude Code started itself.
    @Test(.enabled(if: enabled)) func installAFakeForTheApp() throws {
        let folder = URL(fileURLWithPath: Self.out).appendingPathComponent("app-fake", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let recorded = try #require(try Fixture("03_initialize_control_request").lines[2].data)
        let steps = try TemporaryFolder()
        // VIBEDIFF_CHECK_TURNS: how many turns follow; one by default.
        let turns = Int(ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_TURNS"] ?? "") ?? 1
        _ = try LongConversation.fakeClaude(turns: turns).install(in: steps.url)
        var lines = [String(decoding: recorded, as: UTF8.self)]
        for turn in 1...turns {
            lines += try String(contentsOf: steps.url.appendingPathComponent("\(turn).out"), encoding: .utf8).split(separator: "\n").map(String.init)
        }
        let fake = FakeClaude(steps: [], initialize: .init(output: lines, pause: 0.01))
        print("Installed", try fake.install(in: folder).path)
    }

    // MARK: - Pictures

    @Test(.enabled(if: enabled), arguments: [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)])
    func pictureForTheReadme(_ name: String, _ appearance: NSAppearance.Name) async throws {
        let base = try TemporaryFolder()
        let repo = base.url.appendingPathComponent("coffee-shop", isDirectory: true)
        try PictureScene.makeRepo(repo)
        let fakes = try TemporaryFolder()
        _ = try PictureScene.fake(root: repo.path).install(in: fakes.url)
        let config = try TemporaryFolder()

        PrivatePasteboard.install()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let storage = MemoryStorage()
        storage.write(NSStringFromRect(NSRect(x: 60, y: 60, width: 1300, height: 760)), "VibeDiff.windowFrame")
        let environment = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": config.url.path]
        let claude = fakes.url.appendingPathComponent("claude").path
        let controller = ProjectWindowController(folder: repo, startupCommand: nil, chat: { session in
            ClaudeLaunch.prepare(folder: repo, session: session, environment: environment, claudePath: claude)
        }, storage: storage)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: appearance)
        window.animationBehavior = .none
        controller.showWindow(nil)
        window.orderFrontRegardless()
        defer { window.close() }
        let session = controller.chat.session
        #expect(await waitUntil { session.state == .running && !controller.model.files.isEmpty })
        controller.model.selection = controller.model.files.first { $0.path == "src/cart.ts" }
        #expect(await waitUntil { controller.code.headerPath.hasSuffix("cart.ts") && !controller.code.codeView.rows.isEmpty })
        #expect(session.send(PictureScene.question))
        #expect(await waitUntil(20) { session.hasOpenCard })
        let frames = FrameStandIn(controller)
        await pump(1.5)
        frames.stop()
        try draw(window, "chat-\(name)")

        controller.split.sideItem.isCollapsed = true
        if name == "light" {
            let item = NSMenuItem()
            item.tag = try #require(DiffMode.allCases.firstIndex(of: .split))
            controller.chooseMode(item)
        }
        await pump(0.5)
        try draw(window, name == "light" ? "split-light" : "unified-dark")
    }

    private func draw(_ window: NSWindow, _ name: String) throws {
        window.makeFirstResponder(nil)
        window.displayIfNeeded()
        let frameView = try #require(window.contentView?.superview)
        let rep = try #require(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        let size = NSSize(width: 1700, height: (1700 * frameView.bounds.height / frameView.bounds.width).rounded())
        let image = NSImage(size: size, flipped: false) { rect in
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
            }
            rep.draw(in: rect)
            return true
        }
        let scaled = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        scaled.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: scaled)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try scaled.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Self.out + "/\(name).png"))
        print("\(name).png: window \(window.frame.size), scale \(window.backingScaleFactor)")
    }
}

// MARK: - Helpers

private struct Report {
    private(set) var text = ""
    mutating func add(_ what: String, _ figure: String = "") {
        text += figure.isEmpty ? what + "\n" : "\(what): \(figure)\n"
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
}

private func seconds(_ duration: Duration) -> String { String(format: "%.1f", milliseconds(duration) / 1_000) }

private func size(_ size: NSSize) -> String { "\(Int(size.width)) x \(Int(size.height))" }

private func summary(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "no samples" }
    let sorted = values.sorted()
    func at(_ p: Double) -> String { String(format: "%.2f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
    return "n=\(sorted.count), median \(at(0.5)) ms, p95 \(at(0.95)) ms, p99 \(at(0.99)) ms, max \(String(format: "%.2f", sorted.last!)) ms"
}

private func footprint() -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
    process.arguments = ["-p", String(getpid())]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
    return lines.first { $0.contains("Footprint:") }.map { $0.trimmingCharacters(in: .whitespaces) } ?? "footprint unavailable"
}

/// The full `footprint` and `heap` output, for a closer look.
private func details(_ label: String) {
    for (tool, arguments) in [("footprint", ["-p", String(getpid())]), ("heap", ["-s", "-sortBySize", String(getpid())])] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try? data.write(to: URL(fileURLWithPath: ChatChecks.out + "/\(tool)-\(label).txt"))
    }
}

private func pgrep(_ pattern: String) -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", pattern]
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
}

private func footers(_ session: ChatSession) -> Int {
    session.transcript.items.reduce(0) { count, item in if case .footer = item.content { count + 1 } else { count } }
}

/// A repository with a 1,000-line TypeScript file, a tenth of its lines changed and open in the middle pane.
@MainActor
private func makeRepo(_ fixture: WindowFixture) {
    fixture.git(["init", "-q", "-b", "main"])
    let original = (1...1_000).map { "export const value\($0): number = compute(\($0), offset);\n" }.joined()
    fixture.write("src/big.ts", original)
    fixture.git(["add", "-A"])
    fixture.git(["commit", "-q", "-m", "initial"])
    let changed = (1...1_000).map { $0 % 10 == 0 ? "export const value\($0): number = compute(\($0), offset, rate);\n"
        : "export const value\($0): number = compute(\($0), offset);\n" }.joined()
    fixture.write("src/big.ts", changed)
}

/// Opens a visible window with the big file selected, whose chat runs the fake in `claude` with `config` as Claude Code's folder.
@MainActor
private func open(_ fixture: WindowFixture, claude: URL, config: URL) -> ProjectWindowController {
    let environment = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": config.path]
    let folder = fixture.folder
    let executable = claude.appendingPathComponent("claude").path
    let controller = fixture.open(command: nil, chat: { session in
        ClaudeLaunch.prepare(folder: folder, session: session, environment: environment, claudePath: executable)
    })
    controller.window?.alphaValue = 1
    controller.model.selection = ChangedFile(path: "src/big.ts", status: .modified)
    return controller
}

/// Every recorded project folder in the fake's output becomes `path`, so tool paths lie inside the repository.
private func relocate(_ folder: URL, to path: String) throws {
    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".out") {
        let file = folder.appendingPathComponent(name)
        let text = try String(contentsOf: file, encoding: .utf8)
        try text.replacingOccurrences(of: LongConversation.folder, with: path).write(to: file, atomically: true, encoding: .utf8)
    }
}

/// Reader-thread times of streamed text deltas, matched in order to their arrival on the main thread.
@MainActor
private final class DeltaClock {
    /// Read but not yet applied by a frame.
    var arrived: [ContinuousClock.Instant] = []
    private let read = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
    private var taken = 0
    private weak var connection: ClaudeConnection?

    init(_ session: ChatSession) {
        let read = read
        guard let connection = session.connection else { return }
        self.connection = connection
        connection.onRead.set { message in
            guard Self.isTextDelta(message) else { return }
            let now = ContinuousClock.now
            read.withLock { $0.append(now) }
        }
        let original = connection.onMessage
        connection.onMessage = { [weak self] message in
            MainActor.assumeIsolated {
                guard let self, Self.isTextDelta(message) else { return }
                let index = self.taken
                self.arrived.append(read.withLock { $0[index] })
                self.taken += 1
            }
            original(message)
        }
        Self.current = self
    }

    static weak var current: DeltaClock?

    nonisolated static func isTextDelta(_ message: IncomingMessage) -> Bool {
        if case .stream(let update) = message, case .text = update.event { true } else { false }
    }

    func stop() {
        connection?.onRead.set(nil)
        Self.current = nil
    }
}

/// Drives the chat's frames at 60 Hz in place of the display link, which does not fire while the display sleeps, and
/// times each frame with work: the chat's own frame, then layout and drawing of the window.
@MainActor
private final class FrameStandIn {
    private(set) var frames: [Double] = []
    private(set) var applies: [Double] = []
    private(set) var displays: [Double] = []
    private(set) var commits: [Double] = []
    private(set) var latencies: [Double] = []
    /// Deltas that were read before the previous frame started, yet drawn only by this one.
    private(set) var late = 0
    private var previousStart: ContinuousClock.Instant?
    private var timer: Timer?
    private weak var controller: ProjectWindowController?

    init(_ controller: ProjectWindowController) {
        self.controller = controller
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let controller, let window = controller.window else { return }
        let chat = controller.chat
        var applied: Duration?
        chat.onFrame = { applied = $0 }
        defer { chat.onFrame = nil }
        let clock = DeltaClock.current
        let batch = clock?.arrived ?? []
        let start = ContinuousClock.now
        chat.frameTick()
        let ticked = ContinuousClock.now
        window.displayIfNeeded()
        let displayed = ContinuousClock.now
        CATransaction.flush()
        let end = ContinuousClock.now
        defer { previousStart = start }
        guard let applied else { return }
        frames.append(milliseconds(end - start))
        applies.append(milliseconds(applied))
        displays.append(milliseconds(displayed - ticked))
        commits.append(milliseconds(end - displayed))
        if let clock, !batch.isEmpty {
            latencies += batch.map { milliseconds(end - $0) }
            if let previousStart { late += batch.filter { $0 < previousStart }.count }
            clock.arrived.removeFirst(batch.count)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// The longest wait of a ping sent to the main thread from another thread: how long the main thread was blocked.
private final class Heartbeat: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (running: true, longest: Duration.zero))

    init() {
        let state = state
        let thread = Thread {
            while state.withLock({ $0.running }) {
                let sent = ContinuousClock.now
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let waited = ContinuousClock.now - sent
                    state.withLock { $0.longest = max($0.longest, waited) }
                    answered.signal()
                }
                answered.wait()
                usleep(1_000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() -> Duration {
        state.withLock {
            $0.running = false
            return $0.longest
        }
    }
}

/// The invented conversation of the README pictures: a coffee shop's cart, a fix, and a permission card for the tests.
private enum PictureScene {
    static let question = "The cart total ignores the coupon when an item is free. Can you fix it and run the tests?"
    static let session = "0b9c8d7e-6f5a-4b3c-9d2e-1f0a9b8c7d6e"

    static let cartBefore = """
    import { Coupon, discountFor } from "./coupon";

    export type Line = { price: number; quantity: number };

    export function subtotal(lines: Line[]): number {
      let sum = 0;
      for (const line of lines) sum += line.price * line.quantity;
      return sum;
    }

    export function total(lines: Line[], coupon?: Coupon) {
      const amount = subtotal(lines);
      const paid = lines.every((line) => line.price > 0);
      if (coupon && paid) {
        return amount - discountFor(coupon, amount);
      }
      return amount;
    }

    """

    static let cartAfter = """
    import { Coupon, discountFor } from "./coupon";

    export type Line = { price: number; quantity: number };

    export function subtotal(lines: Line[]): number {
      let sum = 0;
      for (const line of lines) sum += line.price * line.quantity;
      return sum;
    }

    export function total(lines: Line[], coupon?: Coupon) {
      const amount = subtotal(lines);
      if (!coupon) {
        return amount;
      }
      const discount = discountFor(coupon, amount);
      return Math.max(0, amount - discount);
    }

    """

    static let coupon = """
    export type Coupon = { code: string; percent: number };

    export function discountFor(coupon: Coupon, amount: number): number {
      return Math.round(amount * coupon.percent) / 100;
    }

    """

    static let test = """
    import { total } from "../src/cart";

    test("a free item keeps the coupon", () => {
      const lines = [{ price: 4, quantity: 2 }, { price: 0, quantity: 1 }];
      expect(total(lines, { code: "WELCOME", percent: 10 })).toBe(7.2);
    });

    """

    static func makeRepo(_ repo: URL) throws {
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("test"), withIntermediateDirectories: true)
        func git(_ arguments: [String]) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Test User", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
            process.currentDirectoryURL = repo
            var environment = ProcessInfo.processInfo.environment
            for key in environment.keys where key.hasPrefix("GIT_") { environment[key] = nil }
            environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
        git(["init", "-q", "-b", "main"])
        try cartBefore.write(to: repo.appendingPathComponent("src/cart.ts"), atomically: true, encoding: .utf8)
        try coupon.write(to: repo.appendingPathComponent("src/coupon.ts"), atomically: true, encoding: .utf8)
        try "# Coffee Shop\n\nA small ordering app.\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        git(["add", "-A"])
        git(["commit", "-q", "-m", "Add the cart"])
        try cartAfter.write(to: repo.appendingPathComponent("src/cart.ts"), atomically: true, encoding: .utf8)
        try test.write(to: repo.appendingPathComponent("test/cart.test.ts"), atomically: true, encoding: .utf8)
    }

    static func fake(root: String) -> FakeClaude {
        var count = 0
        func json(_ value: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys]), as: UTF8.self)
        }
        func uuid() -> String {
            count += 1
            return String(format: "00000000-0000-4000-8000-%012d", count)
        }
        func streamed(_ id: String, _ text: String) -> [String] {
            func event(_ event: [String: Any]) -> String {
                json(["type": "stream_event", "event": event, "session_id": session, "parent_tool_use_id": NSNull(), "uuid": uuid(), "api_message_id": id])
            }
            var lines = [event(["type": "message_start", "message": ["id": id, "type": "message", "role": "assistant", "content": []]]),
                         event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]])]
            var start = text.startIndex
            while start < text.endIndex {
                let end = text.index(start, offsetBy: 24, limitedBy: text.endIndex) ?? text.endIndex
                lines.append(event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text[start..<end])]]))
                start = end
            }
            return lines + [assistant(id, ["type": "text", "text": text]), event(["type": "content_block_stop", "index": 0]), event(["type": "message_stop"])]
        }
        func assistant(_ id: String, _ block: [String: Any]) -> String {
            json(["type": "assistant", "message": ["id": id, "type": "message", "role": "assistant", "model": "claude-haiku-5-5", "content": [block]],
                  "parent_tool_use_id": NSNull(), "session_id": session, "uuid": uuid()])
        }
        func tool(_ id: String, _ name: String, _ input: [String: Any], result: String) -> [String] {
            [assistant("msg_\(id)", ["type": "tool_use", "id": id, "name": name, "input": input]),
             json(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": result, "is_error": false]]],
                   "parent_tool_use_id": NSNull(), "session_id": session, "uuid": uuid()])]
        }
        func numbered(_ text: String) -> String {
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { "\($0.offset + 1)\t\($0.element)" }.joined(separator: "\n")
        }
        let explanation = """
        Found it. `total` only applied the coupon when **every** line had a price, so one free cookie dropped the discount:

        ```ts
        const paid = lines.every((line) => line.price > 0);
        if (coupon && paid) {
        ```

        The fix applies the discount to the whole subtotal and never goes below zero. I also added a test for a free item.
        """
        var lines = [json(["type": "system", "subtype": "init", "cwd": root, "session_id": session, "model": "claude-haiku-5-5",
                           "permissionMode": "default", "claude_code_version": "2.1.352", "tools": ["Bash", "Edit", "Read", "Write"]])]
        lines += streamed("msg_a", "I'll look at the cart and the coupon code first.")
        lines += tool("toolu_1", "Read", ["file_path": "\(root)/src/cart.ts"], result: numbered(cartBefore))
        lines += tool("toolu_2", "Read", ["file_path": "\(root)/src/coupon.ts"], result: numbered(coupon))
        lines += streamed("msg_b", explanation)
        lines += tool("toolu_3", "Edit", ["file_path": "\(root)/src/cart.ts", "old_string": "if (coupon && paid) {", "new_string": "if (!coupon) {"],
                      result: "The file \(root)/src/cart.ts has been updated.")
        lines += tool("toolu_4", "Write", ["file_path": "\(root)/test/cart.test.ts", "content": test],
                      result: "File created successfully at: \(root)/test/cart.test.ts")
        lines.append(assistant("msg_c", ["type": "tool_use", "id": "toolu_5", "name": "Bash", "input": ["command": "npm test", "description": "Run the unit tests"]]))
        lines.append(json(["type": "control_request", "request_id": "req_1", "request": [
            "subtype": "can_use_tool", "tool_name": "Bash", "display_name": "Bash", "tool_use_id": "toolu_5",
            "input": ["command": "npm test", "description": "Run the unit tests"], "description": "Run the unit tests",
            "permission_suggestions": [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test"]],
                                        "behavior": "allow", "destination": "localSettings"]],
        ] as [String: Any]]))
        return FakeClaude(steps: [.init(output: lines, pause: 0.02)])
    }
}
