import AppKit
import Foundation
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// A project window whose chat runs a fake `claude` with a temporary config folder, never the user's own.
@MainActor
final class ContinueProbe {
    static let resumeID = "11111111-2222-4333-8444-555555555555"

    let fixture = WindowFixture()
    let config = try! TemporaryFolder()
    let fakeFolder = try! TemporaryFolder()
    private(set) var controller: ProjectWindowController!
    private(set) var keyboard: Keyboard!

    private final class Counter { var count = 0 }
    /// Each launch gets its own copy of the fake, so a process that is still ending does not mix its files in.
    private let counter = Counter()
    var launches: Int { counter.count }

    init(_ fake: FakeClaude = try! FakeClaude(replaying: Fixture("01_plain_text"))) throws {
        let environment = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": config.url.path]
        let folder = fixture.folder
        let counter = counter, fakes = fakeFolder.url
        controller = fixture.open(command: nil, chat: { session in
            counter.count += 1
            let launchFolder = fakes.appendingPathComponent("\(counter.count)", isDirectory: true)
            guard let claude = try? fake.install(in: launchFolder) else { return .failure(.notFound) }
            return ClaudeLaunch.prepare(folder: folder, session: session, environment: environment, claudePath: claude.path)
        })
        keyboard = Keyboard(controller)
    }

    var launchFolder: URL { fakeFolder.url.appendingPathComponent("\(launches)", isDirectory: true) }

    func tearDown() { fixture.tearDown() }

    var session: ChatSession { controller.chat.session }
    var contents: [ChatItemContent] { session.transcript.items.map(\.content) }
    /// Of the latest launch.
    var arguments: [String] { (try? FakeClaude(steps: []).arguments(in: launchFolder)) ?? [] }

    /// The folder as Claude Code's getcwd gives it: links resolved by realpath (/var is /private/var).
    var folderOnDisk: String {
        fixture.folder.withUnsafeFileSystemRepresentation { path in
            let resolved = realpath(path!, nil)!
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    /// Where Claude Code keeps this folder's transcripts.
    var projectFolderName: String { TranscriptHistory.folderName(for: folderOnDisk) }

    /// Every recorded `cwd` in the file becomes this folder, as Claude Code would have written it here.
    func writeTranscript(_ data: Data, session: String = ContinueProbe.resumeID) throws {
        let directory = config.url.appendingPathComponent("projects/\(projectFolderName)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = String(decoding: data, as: UTF8.self).replacing(/"cwd": ?"[^"]*"/, with: "\"cwd\": \"\(folderOnDisk)\"")
        try Data(text.utf8).write(to: directory.appendingPathComponent(session + ".jsonl"))
    }

    /// The app's menu item, aimed at this window: other suites may put up their own main menu meanwhile.
    private(set) lazy var menuItem: NSMenuItem = {
        let item = MainMenu.make(recent: NSMenu()).items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.action == #selector(ProjectWindowController.continueLastConversation(_:)) }!
        item.target = controller
        return item
    }()

    var menuIsEnabled: Bool { controller.validateMenuItem(menuItem) }

    func chooseContinue() {
        NSApp.sendAction(menuItem.action!, to: menuItem.target, from: menuItem)
    }

    /// The longest frame of this chat's own work while `body` runs and until `until` holds; other suites may keep the
    /// main thread busy meanwhile, which is not counted.
    func longestFrame(until: () -> Bool, _ body: () -> Void) async -> Duration {
        var longest = Duration.zero
        controller.chat.onFrame = { longest = max(longest, $0) }
        defer { controller.chat.onFrame = nil }
        body()
        _ = await waitUntil(60, until)
        return longest
    }
}

/// One user line and one answer per turn, as Claude Code writes them.
nonisolated func transcript(cwd: String, turns: [(user: String, answer: String)]) -> Data {
    var lines: [String] = []
    var parent: String?
    for (number, turn) in turns.enumerated() {
        for (type, message) in [("user", ["role": "user", "content": turn.user] as [String: Any]),
                                ("assistant", ["id": "msg_\(number)", "role": "assistant", "content": [["type": "text", "text": turn.answer]]])] {
            let uuid = UUID().uuidString.lowercased()
            let value: [String: Any] = ["type": type, "uuid": uuid, "parentUuid": parent ?? NSNull(), "isSidechain": false, "cwd": cwd,
                                        "message": message]
            lines.append(String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self))
            parent = uuid
        }
    }
    return Data(lines.joined(separator: "\n").utf8)
}

/// The spec's long conversation as a transcript file: turns of a 300-character message, a 2,000-character markdown
/// answer with a 40-line TypeScript block, and 5 Bash calls with 8 KB results, until `bytes` is reached.
nonisolated func longTranscript(cwd: String, bytes: Int) -> (data: Data, turns: Int) {
    var lines: [String] = []
    var size = 0
    var parent: String?
    var turns = 0
    func add(_ value: [String: Any]) {
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]), as: UTF8.self)
        size += line.utf8.count + 1
        lines.append(line)
    }
    func entry(_ type: String, _ message: [String: Any], extra: [String: Any] = [:]) {
        let uuid = UUID().uuidString.lowercased()
        var value: [String: Any] = ["type": type, "uuid": uuid, "parentUuid": parent ?? NSNull(), "isSidechain": false, "cwd": cwd,
                                    "message": message]
        value.merge(extra) { $1 }
        add(value)
        parent = uuid
    }
    let code = (1...40).map { "  const value\($0): number = compute(\($0)) + offset;" }.joined(separator: "\n")
    let prose = String(repeating: "The change keeps **memory** low and the `view` fast. ", count: 18)
    let answer = "## Turn summary\n\n\(prose)\n\n```ts\nfunction run(offset: number) {\n\(code)\n}\n```\n\n- one\n- two\n"
    let output = String(repeating: "line of build output 0123456789\n", count: 256)
    while size < bytes {
        turns += 1
        entry("user", ["role": "user", "content": "Turn \(turns): " + String(repeating: "please check this. ", count: 15)])
        entry("assistant", ["id": "msg_\(turns)", "role": "assistant", "content": [["type": "text", "text": answer]]])
        for call in 1...5 {
            let id = "toolu_\(turns)_\(call)"
            entry("assistant", ["id": "msg_\(turns)_\(call)", "role": "assistant", "content": [
                ["type": "tool_use", "id": id, "name": "Bash", "input": ["command": "npm test -- \(call)"]],
            ]])
            entry("user", ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": output]]],
                  extra: ["toolUseResult": ["stdout": output, "stderr": "", "interrupted": false]])
        }
        add(["type": "last-prompt", "leafUuid": parent!])
    }
    return (Data(lines.joined(separator: "\n").utf8), turns)
}

/// A debug build renders several times slower than the app.
#if DEBUG
let frameLimit = Duration.milliseconds(150)
#else
let frameLimit = Duration.milliseconds(50)
#endif

@Suite(.serialized) @MainActor
struct ContinueConversationTests {
    @Test func resumesTheLatest() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        try probe.writeTranscript(Data(contentsOf: Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")))
        #expect(await waitUntil { probe.session.state == .running })

        probe.chooseContinue()
        #expect(await waitUntil { probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] })
        #expect(probe.session.sessionID == ContinueProbe.resumeID)
        #expect(probe.contents == [
            .user("Reply with the word ok", queued: false), .text("ok", streaming: false),
            .user("Reply with the word ok again", queued: false), .text("ok", streaming: false),
            .user("Reply with the word ok a third time", queued: false), .text("ok", streaming: false),
            .divider("Continued"),
        ])
        #expect(await waitUntil { probe.controller.chat.textView.string.contains("\u{2014} Continued \u{2014}") })
        #expect(probe.controller.chat.textView.string.hasPrefix("Reply with the word ok\n"))
    }

    @Test func theConversationThisWindowStartedIsNotTheOneContinued() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        let fixture = Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")
        try probe.writeTranscript(Data(contentsOf: fixture))
        #expect(await waitUntil { probe.session.state == .running })
        let started = try #require(probe.session.sessionID)
        // Newer, as if Claude Code had written the window's own conversation already.
        try probe.writeTranscript(Data(contentsOf: fixture), session: started)

        probe.chooseContinue()
        #expect(await waitUntil { probe.launches == 2 && probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] })
    }

    @Test func resumingOneOfTheList() async throws {
        let probe = try ContinueProbe(), other = "22222222-2222-4333-8444-555555555555"
        defer { probe.tearDown() }
        let cwd = probe.folderOnDisk, pane = probe.controller.rightPane
        try probe.writeTranscript(transcript(cwd: cwd, turns: [("Add coupons", "Done.")]), session: other)
        try probe.writeTranscript(transcript(cwd: cwd, turns: [("Fix the total", "Fixed.")]))
        #expect(await waitUntil { probe.controller.chat.input.slashMenu.commands.last?.name == "resume" })
        func open(_ text: String) async throws -> ResumeMenu {
            let chat = probe.controller.chat
            chat.input.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            chat.input.textView.onReturn?()
            let menu = try #require(chat.resumeMenu)
            #expect(await waitUntil { !menu.list.rows.isEmpty })
            #expect(chat.input.textView.string.isEmpty && probe.controller.window?.firstResponder === menu.list)
            return menu
        }
        // Return in the list of commands is enough.
        var menu = try await open("/resu")
        #expect(Set(menu.list.rows.map(\.title)) == ["Add coupons", "Fix the total"])
        menu.list.onCancel()
        #expect(probe.controller.chat.resumeMenu == nil && probe.controller.window?.firstResponder === probe.controller.chat.input.textView)

        menu = try await open("/resume coup")
        #expect(await waitUntil { menu.list.shown.map(\.title) == ["Add coupons"] })
        menu.list.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await waitUntil { probe.arguments.suffix(2) == ["--resume", other] && probe.session.state == .running })
        #expect(pane.chats.count == 1 && probe.contents == [.user("Add coupons", queued: false), .text("Done.", streaming: false), .divider("Continued")])

        // This one has messages now, so the next goes beside it.
        menu = try await open("/resume")
        #expect(menu.list.rows.map(\.title) == ["Fix the total"])
        menu.list.onChoose(menu.list.rows[0])
        #expect(await waitUntil { pane.chats.count == 2 && probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] && probe.session.state == .running })
        #expect(probe.contents.first == .user("Fix the total", queued: false))
        // One that is open is only shown.
        menu = try await open("/resume")
        #expect(menu.list.rows.map(\.title) == ["Add coupons"] && menu.list.rows[0].trailing.hasPrefix("open"))
        let launches = probe.launches
        menu.list.onChoose(menu.list.rows[0])
        #expect(pane.current === pane.chats[0] && pane.chats.count == 2 && probe.launches == launches)
    }

    /// In a tab of its own, beside one that was used.
    @Test(arguments: [0, 1, 2, 3]) func aLongConversationOpensAtItsEnd(_ seed: Int) async throws {
        let probe = try ContinueProbe(), pane = probe.controller.rightPane
        defer { probe.tearDown() }
        let cwd = probe.folderOnDisk
        try probe.writeTranscript(Self.mixed(cwd: cwd, turns: 40 + seed * 37))
        try probe.writeTranscript(transcript(cwd: cwd, turns: [("Short", "Yes.")]), session: "22222222-0000-4333-8444-55555555555\(seed)")
        probe.controller.window?.setContentSize(NSSize(width: 1500, height: 900))
        #expect(await waitUntil { probe.controller.chat.input.slashMenu.commands.last?.name == "resume" })
        for text in ["/resume Short", "/resume First"] {
            let chat = probe.controller.chat
            chat.input.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            chat.input.textView.onReturn?()
            #expect(await waitUntil { chat.resumeMenu?.list.shown.count == 1 })
            chat.resumeMenu?.list.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(await waitUntil { probe.session.state == .running && !probe.contents.isEmpty })
        }
        let view = probe.controller.chat.textView
        #expect(await waitUntil(20) { pane.chats.count == 2 && !view.hasWaitingItems && view.string.contains("First question") })
        for _ in 0..<10 {
            await pump(0.1)
            probe.controller.window?.displayIfNeeded()
        }
        let shown = view.enclosingScrollView!.contentView.documentVisibleRect
        #expect(view.isScrolledToEnd, "\(shown.maxY) of \(view.frame.height)")
        // The height can be a guess that is too large: the last line has to be there.
        let viewport = try #require(view.textLayoutManager?.textViewportLayoutController.viewportRange), content = try #require(view.textLayoutManager?.textContentManager)
        #expect(content.offset(from: viewport.endLocation, to: content.documentRange.endLocation) <= 2)
        #expect(view.distanceOfTextToEnd.map { $0 > -1 && $0 < 60 } == true, "\(String(describing: view.distanceOfTextToEnd))")
    }

    /// Short and long answers with everything that has another height than plain text, and many calls.
    private static func mixed(cwd: String, turns: Int) -> Data {
        var lines: [String] = [], parent: String?
        func add(_ type: String, _ message: [String: Any]) {
            let id = UUID().uuidString.lowercased()
            lines.append(String(decoding: try! JSONSerialization.data(withJSONObject: ["type": type, "uuid": id, "parentUuid": parent ?? NSNull(), "isSidechain": false, "cwd": cwd, "message": message] as [String: Any]), as: UTF8.self))
            parent = id
        }
        for turn in 0..<turns {
            add("user", ["role": "user", "content": turn == 0 ? "First question" : String(repeating: "And then this one? ", count: 1 + turn % 9)])
            for call in 0..<(turn % 7) {
                add("assistant", ["id": "m\(turn)-\(call)t", "role": "assistant", "content": [["type": "thinking", "thinking": "", "signature": "x"]]])
                add("assistant", ["id": "m\(turn)-\(call)", "role": "assistant", "content": [["type": "tool_use", "id": "t\(turn)-\(call)", "name": "Bash", "input": ["command": "cd /tmp/shop && npm test -- \(call)", "description": "Run test \(call)"]]]])
                add("user", ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(turn)-\(call)", "content": "ok"]]])
            }
            let answer = ["Done.", "## Part\n\nSome `code` and **bold** text. " + String(repeating: "It goes on for a while. ", count: turn % 40), "| File | What |\n|---|---|\n| `a.ts` | " + String(repeating: "Many words here. ", count: 12) + " |\n| b | c |", "```ts\n" + String(repeating: "const a = 1\n", count: turn % 30) + "```"]
            add("assistant", ["id": "m\(turn)", "role": "assistant", "content": [["type": "text", "text": answer[turn % 4] + "\n\n" + answer[(turn / 4) % 4]]]])
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    @Test func withoutTranscriptUsesContinue() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        probe.chooseContinue()
        #expect(await waitUntil { probe.arguments.last == "--continue" })
        #expect(probe.contents == [.note(.info, "Earlier messages could not be shown.")])
        #expect(probe.session.state == .running)
    }

    @Test func anUnreadableTranscriptStillResumes() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        try probe.writeTranscript(Data("not json\n{\"type\": \"user\"}\n".utf8))
        probe.chooseContinue()
        #expect(await waitUntil { probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] })
        #expect(probe.contents == [.note(.info, "Earlier messages could not be shown.")])
    }

    @Test func largeTranscriptStaysOffTheMainThread() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        // Off the main thread, which other suites time meanwhile.
        let cwd = probe.folderOnDisk
        let long = await Task.detached { longTranscript(cwd: cwd, bytes: 10 << 20) }.value
        #expect(long.data.count >= 10 << 20)
        try probe.writeTranscript(long.data)
        #expect(await waitUntil { probe.session.state == .running })
        let textView = probe.controller.chat.textView

        var returnedAfter = Duration.zero
        let longest = await probe.longestFrame(until: { textView.string.hasPrefix("Turn 1: ") }) {
            let started = ContinuousClock.now
            probe.chooseContinue()
            returnedAfter = .now - started
            #expect(probe.contents.isEmpty)
        }
        #expect(returnedAfter < .milliseconds(50))
        #expect(textView.string.hasPrefix("Turn 1: "))
        #expect(probe.contents.filter { if case .user = $0 { true } else { false } }.count == long.turns)
        #expect(probe.contents.last == .divider("Continued"))
        #expect(longest < frameLimit, "longest frame \(longest)")

        // The one other piece of main-thread work: the entries become chat items.
        let file = probe.config.url.appendingPathComponent("projects/\(probe.projectFolderName)/\(ContinueProbe.resumeID).jsonl")
        let entries = try await Task.detached { try TranscriptHistory.entries(in: file) }.value
        var transcript = ChatTranscript(root: probe.fixture.folder)
        let loading = ContinuousClock.now
        _ = transcript.load(entries)
        let loaded = ContinuousClock.now - loading
        #expect(loaded < frameLimit, "loading \(loaded)")
    }

    @Test func aVeryLargeAnswerRendersOffTheMainThread() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        let block = "## Part\n\nSome **bold** words and `code`.\n\n```ts\n" + String(repeating: "const a: number = 1;\n", count: 30) + "```\n\n"
        let answer = String(repeating: block, count: 500) + "Last line."
        #expect(answer.utf8.count > 300_000)
        try probe.writeTranscript(transcript(cwd: probe.folderOnDisk,
                                             turns: [("First question", "Short answer."), ("Second question", answer)]))
        #expect(await waitUntil { probe.session.state == .running })
        let textView = probe.controller.chat.textView
        let longest = await probe.longestFrame(until: { textView.string.contains("Last line.") }) {
            probe.chooseContinue()
        }
        #expect(textView.string.hasPrefix("First question"))
        #expect(!textView.string.contains("## Part") && !textView.string.contains("**bold**"))
        #expect(longest < frameLimit, "longest frame \(longest)")
    }

    @Test func waitingItemsEndAsARenderAtOnce() {
        func assistant(_ block: ContentBlock) -> HistoryEntry {
            .message(.assistant(AssistantBlock(messageID: UUID().uuidString, block: block, parentToolUseID: nil, isSynthetic: false,
                                               isAborted: false, error: nil, apiError: nil)))
        }
        let history: [HistoryEntry] = (1...30).flatMap { turn -> [HistoryEntry] in
            [.user("Question \(turn)"), assistant(.text("Answer **\(turn)** with `code`.")),
             assistant(.toolUse(id: "t\(turn)", name: "Bash", input: .object(["command": .string("echo \(turn)")]))),
             .message(.toolResults([ToolResult(toolUseID: "t\(turn)", text: "\(turn)", isError: false, details: nil, notExecuted: false)],
                                   parentToolUseID: nil))]
        }
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/tmp"))
        let loaded = transcript.load(history)
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: transcript.root)
        view.apply(loaded, from: transcript, renderer: renderer, until: .now)
        #expect(view.hasWaitingItems)
        #expect(view.conversation.string == "\u{2014} Continued \u{2014}\n")

        // An item changed after it was rendered, while it still waits, shows as it is when it is put in.
        view.apply([], from: transcript, renderer: renderer, until: .now)
        view.apply([], from: transcript, renderer: renderer, until: .now)
        let toolLine = transcript.items.lastIndex { if case .tools = $0.content { true } else { false } }!
        view.apply(transcript.toggle(transcript.items[toolLine].id), from: transcript, renderer: renderer, until: .now)
        var frames = 0
        while view.hasWaitingItems, frames < 1_000 {
            view.apply([], from: transcript, renderer: renderer, until: .now)
            frames += 1
        }
        #expect(frames > 2)

        let (whole, wholeWindow) = ChatRendererTests.chatView()
        defer { wholeWindow.close() }
        whole.apply(transcript.items.indices.map { .inserted($0) }, from: transcript, renderer: ChatRenderer(root: transcript.root))
        #expect(view.string == whole.string)
        #expect(view.textStorage!.isEqual(to: whole.textStorage!))
        #expect(view.string.hasPrefix("Question 1\n"))
        for item in transcript.items.suffix(3) {
            #expect(view.range(ofItem: item.id) == whole.range(ofItem: item.id))
        }
    }

    @Test func aFrameRendersOneItemPastItsTime() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/tmp"))
        let loaded = transcript.load((1...5).map { .user("Question \($0)") })
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: transcript.root)
        view.apply(loaded, from: transcript, renderer: renderer, until: .now)
        #expect(view.hasWaitingItems)
        // Frames that each bring a new item and have no time left: the new item is the one rendered.
        for number in 1...5 {
            view.apply(transcript.add(.note(.info, "live \(number)")), from: transcript, renderer: renderer, until: .now)
        }
        #expect(view.conversation.string.hasSuffix("live 5\n"))
        // So the five waiting items are still all to render, one per frame, and then put in.
        var frames = 0
        while view.hasWaitingItems, frames < 100 {
            view.apply([], from: transcript, renderer: renderer, until: .now)
            frames += 1
        }
        #expect(frames == 6)
        #expect(view.string.hasPrefix("Question 1\n"))
    }

    @Test func aReaderWhoScrolledUpKeepsTheirPlace() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/tmp"))
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: transcript.root)
        // What the window shows already: the reader scrolls up into it while the history waits.
        for number in 1...40 {
            view.apply(transcript.add(.note(.info, "Shown \(number), " + String(repeating: "some words ", count: 20))),
                       from: transcript, renderer: renderer)
        }
        let history: [HistoryEntry] = (1...300).flatMap { turn -> [HistoryEntry] in
            [.user("Question \(turn)"), .message(.assistant(AssistantBlock(
                messageID: "m\(turn)", block: .text((1...30).map { "Answer \(turn), line \($0)." }.joined(separator: "\n\n")),
                parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil)))]
        }
        view.apply(transcript.load(history), from: transcript, renderer: renderer, until: .now)
        #expect(view.hasWaitingItems)

        let clip = view.enclosingScrollView!.contentView
        func lineAtTop() -> String {
            let index = view.characterIndexForInsertion(at: NSPoint(x: 40, y: clip.bounds.minY + 10))
            let text = view.string as NSString
            return text.substring(with: text.paragraphRange(for: NSRange(location: min(index, text.length), length: 0)))
        }
        let layout = view.textLayoutManager!
        layout.ensureLayout(for: layout.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        view.scroll(NSPoint(x: 0, y: (view.frame.height - clip.bounds.height) / 2))
        let before = lineAtTop()
        #expect(before.hasPrefix("Shown") && !before.hasPrefix("Shown 40"))
        var frames = 0
        while view.hasWaitingItems, frames < 2_000 {
            view.apply([], from: transcript, renderer: renderer, until: .now)
            frames += 1
        }
        #expect(view.string.hasPrefix("Question 1\n"))
        #expect(lineAtTop() == before)
        view.textLayoutManager?.textViewportLayoutController.layoutViewport()
        #expect(lineAtTop() == before, "after the next layout")
    }

    @Test func aConversationOfAnotherTabIsNeverContinued() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        #expect(probe.menuIsEnabled)
        probe.keyboard.type("hi")
        probe.keyboard.enter()
        #expect(probe.session.hasSentMessages)
        // The only conversation there is belongs to the first tab: the new tab starts with nothing.
        let first = probe.session
        probe.chooseContinue()
        #expect(probe.controller.rightPane.chats.count == 2 && probe.session !== first && probe.menuIsEnabled)
        #expect(await waitUntil { probe.launches == 2 && probe.session.state == .running })
        #expect(await waitUntil { probe.arguments.contains("--session-id") })
        #expect(probe.contents == [.note(.info, "There is no other earlier conversation.")])
        // With an earlier one on disk, that is the one, and only once.
        try probe.writeTranscript(Data(contentsOf: Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")))
        probe.controller.rightPane.newChat()
        probe.chooseContinue()
        #expect(await waitUntil { probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] })
        #expect(await waitUntil { probe.controller.rightPane.bar.tabs.last?.item.title != "New Chat" })
        let launches = probe.launches
        probe.chooseContinue()
        #expect(probe.controller.rightPane.chats.count == 4)
        #expect(await waitUntil { probe.launches > launches && probe.arguments.contains("--session-id") })
    }

    @Test func chosenTwiceInARowItOpensOnce() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        try probe.writeTranscript(Data(contentsOf: Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")))
        probe.chooseContinue()
        probe.chooseContinue()
        #expect(probe.controller.rightPane.chats.count == 1)
        // Also when two tabs look at the same time, as in two windows.
        let other = probe.controller.rightPane.newChat(continuingLast: true)
        #expect(await waitUntil { probe.controller.rightPane.chats.allSatisfy { $0.session.state == .running } })
        let first = probe.controller.rightPane.chats[0]
        #expect(Set([first, other].map(\.session.sessionID)).count == 2)
        #expect([first, other].contains { $0.session.sessionID == ContinueProbe.resumeID })
    }

    @Test func aClosedConversationEndsBeforeItIsContinued() async throws {
        let probe = try ContinueProbe(FakeClaude(steps: [], atEnd: .init(pause: 1)))
        defer { probe.tearDown() }
        try probe.writeTranscript(Data(contentsOf: Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")))
        probe.chooseContinue()
        #expect(await waitUntil { probe.session.state == .running && probe.session.sessionID == ContinueProbe.resumeID })
        let old = try #require(probe.session.processID)
        click(probe.controller.rightPane.bar.tabs[0].closeButton)
        probe.chooseContinue()
        #expect(await waitUntil { probe.session.state == .running && probe.session.sessionID == ContinueProbe.resumeID })
        #expect(probe.session.processID != old && liveProcesses(group: old) == 0)
    }

    @Test func aRestartNeverTakesTheConversationOfAnotherTab() async throws {
        // Ends at once, before any turn.
        let probe = try ContinueProbe(FakeClaude(start: .init(exitCode: 1), steps: []))
        defer { probe.tearDown() }
        probe.chooseContinue()
        #expect(await waitUntil { probe.session.problem != nil && probe.arguments.last == "--continue" })
        let first = probe.session
        probe.controller.rightPane.newChat()
        probe.session.send("hi")
        #expect(probe.session.hasConversation)
        let launches = probe.launches
        first.restart()
        #expect(await waitUntil { probe.launches > launches && probe.arguments.contains("--session-id") })
        #expect(await waitUntil { first.sessionID != nil && first.sessionID != probe.session.sessionID })
    }

    @Test func onlyOnce() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        probe.chooseContinue()
        #expect(await waitUntil { probe.arguments.last == "--continue" })
        #expect(!probe.session.canContinueLast)
        #expect(!probe.session.hasSentMessages)
    }

    @Test func aProcessWithoutMessagesIsReplaced() async throws {
        let probe = try ContinueProbe()
        defer { probe.tearDown() }
        #expect(await waitUntil { probe.session.processID != nil })
        let first = try #require(probe.session.processID)
        probe.chooseContinue()
        #expect(await waitUntil { probe.arguments.last == "--continue" && probe.session.processID != nil })
        #expect(probe.session.processID != first)
        #expect(await waitUntil { kill(first, 0) != 0 })
    }

    @Test func restartBeforeTheFirstTurnResumesTheSameConversation() async throws {
        // Ends at once, before any system/init.
        let probe = try ContinueProbe(FakeClaude(start: .init(exitCode: 1), steps: []))
        defer { probe.tearDown() }
        try probe.writeTranscript(Data(contentsOf: Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")))
        probe.chooseContinue()
        #expect(await waitUntil { probe.session.problem != nil && probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] })

        probe.session.restart()
        #expect(await waitUntil { probe.launches == 3 && probe.arguments.suffix(2) == ["--resume", ContinueProbe.resumeID] })
        #expect(probe.contents.filter { $0 == .divider("Continued") }.count == 1)
    }

    @Test func restartAfterContinueWithoutTranscriptContinuesAgain() async throws {
        let probe = try ContinueProbe(FakeClaude(start: .init(exitCode: 1), steps: []))
        defer { probe.tearDown() }
        probe.chooseContinue()
        #expect(await waitUntil { probe.session.problem != nil && probe.arguments.last == "--continue" })

        probe.session.restart()
        #expect(await waitUntil { probe.launches == 3 && probe.arguments.last == "--continue" })
        #expect(probe.contents.filter { $0 == .note(.info, "Earlier messages could not be shown.") }.count == 1)
    }
}
