import AppKit
import Foundation
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// A project window whose chat talks to a fake `claude` replaying one recording.
@MainActor
final class ChatProbe {
    let fixture = WindowFixture()
    let recording: Fixture
    let fake: FakeClaude
    let fakeFolder: TemporaryFolder
    private(set) var controller: ProjectWindowController!
    private(set) var keyboard: Keyboard!
    private let recordedFolder: String

    /// `subfolder`: opens that folder of a repository at the fixture's folder, as the app would.
    init(_ name: String, subfolder: String? = nil) throws {
        recording = try Fixture(name)
        fake = try FakeClaude(replaying: recording)
        fakeFolder = try TemporaryFolder()
        let claude = try fake.install(in: fakeFolder.url)
        let root = fixture.folder
        // The recording's project folder becomes this window's folder, so its paths lie inside the repository.
        recordedFolder = recording.json(1)["cwd"]?.stringValue ?? "/Users/user/projects"
        for name in try FileManager.default.contentsOfDirectory(atPath: fakeFolder.url.path) where name.hasSuffix(".out") {
            let file = fakeFolder.url.appendingPathComponent(name)
            let text = try String(contentsOf: file, encoding: .utf8)
            try text.replacingOccurrences(of: recordedFolder, with: root.path).write(to: file, atomically: true, encoding: .utf8)
        }
        if let subfolder {
            fixture.git(["init", "-q", "-b", "main"])
            try FileManager.default.createDirectory(at: root.appendingPathComponent(subfolder), withIntermediateDirectories: true)
        }
        let opened = subfolder.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
        // As ChatSession.live: claude runs at the repository root.
        controller = fixture.open(command: nil, chat: { session in
            let folder = (try? await GitClient.open(opened))?.layout.root ?? opened
            return ClaudeLaunch.prepare(folder: folder, session: session, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path)
        }, subfolder: subfolder)
        keyboard = Keyboard(controller)
    }

    func tearDown() { fixture.tearDown() }

    func release() {
        controller = nil
        keyboard = nil
    }

    /// A recorded line as it reads with this window's folder in place of the recorded one.
    func relocated(_ number: Int) -> JSONValue {
        func map(_ value: JSONValue) -> JSONValue {
            switch value {
            case .string(let text): .string(text.replacingOccurrences(of: recordedFolder, with: fixture.folder.path))
            case .array(let values): .array(values.map(map))
            case .object(let members): .object(members.mapValues(map))
            default: value
            }
        }
        return map(recording.json(number))
    }

    var chat: ChatViewController { controller.chat }
    var text: String { chat.textView.string }
    var input: String { chat.input.textView.string }

    /// Every line the fake read, except `initialize`.
    var received: [JSONValue] {
        ((try? fake.received(in: fakeFolder.url)) ?? []).filter { $0["request"]?["subtype"]?.stringValue != "initialize" }
    }

    var userMessages: [String] {
        received.filter { $0["type"]?.stringValue == "user" }.compactMap { $0["message"]?["content"]?.stringValue }
    }

    var answers: [JSONValue] {
        received.filter { $0["type"]?.stringValue == "control_response" }.compactMap { $0["response"]?["response"] }
    }

    func send(_ message: String) {
        keyboard.type(message)
        keyboard.enter()
    }

    /// The open card on screen, if any.
    var card: ChatCardView? {
        guard let item = chat.session.transcript.items.last(where: {
            if case .card(_, .open) = $0.content { true } else { false }
        }), let range = chat.textView.range(ofItem: item.id), range.length > 0,
              let attachment = chat.textView.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? ChatCardAttachment
        else { return nil }
        return attachment.card
    }

    func openCard(_ title: String) async -> PermissionCardView? {
        await open(PermissionCardView.self, title)
    }

    func open<Card: ChatCardView>(_ type: Card.Type, _ title: String) async -> Card? {
        _ = await waitUntil { (self.card as? Card)?.title == title }
        return card as? Card
    }
}

@Suite(.serialized) @MainActor
struct ChatPaneTests {
    @Test func returnSendsAndShiftReturnAddsALine() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        #expect(probe.chat.hasFocus)
        probe.keyboard.type("a")
        probe.keyboard.press("\r", code: 36, .shift)
        probe.keyboard.type("b")
        #expect(probe.input == "a\nb")
        probe.keyboard.enter()
        #expect(await waitUntil { probe.userMessages == ["a\nb"] })
        #expect(probe.input.isEmpty)
        #expect(probe.text.hasPrefix("a\nb\n"))
    }

    @Test func returnWhileComposingCommitsInsteadOfSending() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        let field = probe.chat.input.textView
        field.setMarkedText("ư", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(field.hasMarkedText())
        probe.keyboard.enter()
        #expect(!field.hasMarkedText())
        await pump(0.5)
        #expect(probe.userMessages.isEmpty)
        #expect(probe.input.hasPrefix("ư"))
        #expect(probe.chat.session.transcript.items.isEmpty)
    }

    @Test func emptyInputSendsNothing() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        probe.send("  \n ")
        await pump(0.5)
        #expect(probe.userMessages.isEmpty)
        #expect(probe.chat.session.transcript.items.isEmpty)
    }

    @Test func permissionCardAllows() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        probe.send("Create a file")
        let card = try #require(await probe.openCard("Write a.txt"))
        #expect(probe.text.contains("Writing the file."))
        #expect([card.allowButton, card.allowAlwaysButton, card.denyButton].map(\.title) == ["Allow", "Allow Always", "Deny"])
        #expect(!card.allowAlwaysButton.isHidden)

        click(card.allowButton)
        #expect(await waitUntil { probe.answers.count == 1 })
        #expect(probe.received.last == probe.relocated(19))
        #expect(probe.card == nil)
        #expect(await waitUntil { probe.text.contains("Allowed Write a.txt") })
        #expect(await waitUntil { probe.text.contains("Done.") })
    }

    @Test func titlesAreRelativeToTheRepositoryRootInASubfolder() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed", subfolder: "sub/deeper")
        defer { probe.tearDown() }
        probe.send("Create a file")
        let card = try #require(await probe.openCard("Write a.txt"))
        #expect(card.title == "Write a.txt")
        #expect(probe.chat.session.transcript.root.resolvingSymlinksInPath() == probe.fixture.folder.resolvingSymlinksInPath())
        let input = JSONValue.object(["file_path": .string(probe.fixture.folder.path + "/other/b.txt")])
        #expect(ToolSummary.make(name: "Edit", input: input, root: probe.chat.session.transcript.root).filePath == "other/b.txt")
        click(card.allowButton)
        #expect(await waitUntil { probe.text.contains("Allowed Write a.txt") })
    }

    @Test func cardsStillAnswerAfterAFullReload() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        probe.send("Create a file")
        let first = try #require(await probe.openCard("Write a.txt"))
        // A batch that does not fit the view makes it render everything again.
        probe.chat.session.onChange?([.updated(10_000)])
        probe.chat.frameTick()
        let card = try #require(probe.card as? PermissionCardView)
        #expect(card !== first)
        click(card.allowButton)
        #expect(await waitUntil { probe.answers.count == 1 })
    }

    @Test func aCardWhoseAnswerWasNotSentCanBeAnsweredAgain() async throws {
        let request = PermissionRequest(requestID: "r1", toolName: "Bash", displayName: "Bash", input: .object(["command": .string("ls")]),
                                        description: nil, suggestions: [], blockedPath: nil, toolUseID: nil)
        let card = PermissionCardView(request: request, title: "Bash: ls")
        var sent = false
        var tries = 0
        card.onAnswer = { _, _ in
            tries += 1
            return sent
        }
        click(card.allowButton)
        #expect(tries == 1 && card.allowButton.isEnabled && card.denyButton.isEnabled)
        sent = true
        click(card.denyButton)
        #expect(tries == 2 && !card.allowButton.isEnabled && !card.denyButton.isEnabled)
    }

    @Test func allowAlwaysSaysWhatItDoes() async throws {
        let probe = try ChatProbe("05_tool_permission_denied")
        defer { probe.tearDown() }
        probe.send("Run ls")
        #expect(await waitUntil { probe.text.contains("Done.") && !probe.chat.session.isBusy })
        probe.send("Two things")
        let write = try #require(await probe.openCard("Write b.txt"))
        #expect(write.alwaysText.contains("Accept edits for the rest of this session"))
        click(write.allowButton)
        let bash = try #require(await probe.openCard("Bash: rm -rf /tmp/nothing-here"))
        #expect(bash.alwaysText.contains("Always allow `Bash(rm -rf /tmp/nothing-here)` in this project"))
        #expect(bash.alwaysText.contains(".claude/settings.local.json"))
    }

    @Test func denySendsTheReason() async throws {
        let probe = try ChatProbe("05_tool_permission_denied")
        defer { probe.tearDown() }
        probe.send("Run ls")
        #expect(await waitUntil { !probe.chat.session.isBusy && probe.text.contains("Done.") })
        probe.send("Two things")
        let write = try #require(await probe.openCard("Write b.txt"))
        write.reasonField.stringValue = "use b"
        click(write.denyButton)
        #expect(await waitUntil { probe.answers.count == 1 })
        #expect(probe.answers.last == .object(["behavior": .string("deny"), "message": .string("use b")]))
        #expect(await waitUntil { probe.text.contains("Denied Write b.txt: use b") })

        let bash = try #require(await probe.openCard("Bash: rm -rf /tmp/nothing-here"))
        click(bash.denyButton)
        #expect(await waitUntil { probe.answers.count == 2 })
        #expect(probe.answers.last == .object(["behavior": .string("deny"), "message": .string("The user denied this request.")]))
    }

    @Test func returnNeverAnswersACard() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        probe.send("Create a file")
        let card = try #require(await probe.openCard("Write a.txt"))
        probe.chat.focus()
        probe.send("x")
        #expect(await waitUntil { probe.userMessages == ["Create a file", "x"] })
        await pump(0.3)
        #expect(probe.answers.isEmpty)
        #expect(probe.card === card)
    }

    @Test func stopButtonInterrupts() async throws {
        let probe = try ChatProbe("11_interrupt_streaming_turn")
        defer { probe.tearDown() }
        #expect(probe.chat.input.sendButton.title == "Send")
        probe.send("Write sixty words")
        #expect(await waitUntil { probe.text.contains("word4") })
        #expect(probe.chat.input.isBusy && probe.chat.input.sendButton.title == "Stop")
        click(probe.chat.input.sendButton)
        #expect(await waitUntil { probe.received.last?["request"]?["subtype"]?.stringValue == "interrupt" })
        #expect(await waitUntil { !probe.chat.input.isBusy && probe.chat.input.sendButton.title == "Send" })
    }

    @Test func staysOnTextKit2() async throws {
        for name in ["04_tool_permission_allowed", "15_slash_commands"] {
            let view = ChatTextView(usingTextLayoutManager: true)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.alphaValue = 0.01
            defer { window.close() }
            let scroll = NSScrollView()
            scroll.documentView = view
            window.contentView = scroll
            view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
            view.autoresizingMask = [.width]
            window.orderFrontRegardless()

            let recording = try Fixture(name)
            let root = URL(fileURLWithPath: recording.json(1)["cwd"]?.stringValue ?? "/", isDirectory: true)
            var transcript = ChatTranscript(root: root)
            let renderer = ChatRenderer(root: root)
            for output in recording.outputs {
                let changes = transcript.apply(output.message)
                view.apply(changes, from: transcript, renderer: renderer)
            }
            #expect(!transcript.items.isEmpty)
            for item in transcript.items {
                #expect(view.range(ofItem: item.id) != nil)
            }
            view.scrollToEndOfDocument(nil)
            window.displayIfNeeded()
            #expect(view.textLayoutManager != nil)
        }
    }

    @Test func copiesSelectedText() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        probe.send("Create a file")
        let card = try #require(await probe.openCard("Write a.txt"))
        click(card.allowButton)
        #expect(await waitUntil { probe.text.contains("Done.") })
        let view = probe.chat.textView
        view.selectAll(nil)
        NSPasteboard.general.clearContents()
        view.copy(nil)
        let copied = try #require(NSPasteboard.general.string(forType: .string))
        #expect(copied.contains("Writing the file.") && copied.contains("Done."))
    }

    @Test func closingTheWindowReleasesTheChatAndEndsItsInput() async throws {
        let probe = try ChatProbe("04_tool_permission_allowed")
        defer { probe.tearDown() }
        weak var weakChat: ChatViewController?
        do {
            let controller: ProjectWindowController = probe.controller
            weakChat = controller.chat
            #expect(await waitUntil { controller.chat.session.state == .running })
            controller.window?.close()
            probe.fixture.forget(controller)
        }
        probe.release()
        #expect(await waitUntil { weakChat == nil })
        #expect(await waitUntil { probe.fake.sawEndOfInput(in: probe.fakeFolder.url) })
    }

    @Test func appliesDeltasOncePerFrame() async throws {
        let folder = try TemporaryFolder()
        let session = ChatSession(root: folder.url, launcher: WindowFixture.noClaude)
        let chat = ChatViewController(session: session, model: ProjectModel(folder: folder.url))
        _ = chat.view
        for index in 0..<50 {
            session.receive(.stream(StreamUpdate(messageID: "m", parentToolUseID: nil, event: .text(index: 0, "word\(index) "))))
        }
        #expect(session.transcript.items.count == 1)
        #expect(!chat.textView.string.contains("word0"))
        #expect(chat.isFrameClockRunning)
        chat.frameTick()
        #expect(chat.textView.string.contains("word0 word1"))
        #expect(chat.textView.string.contains("word49"))
        #expect(!chat.isFrameClockRunning)
    }

    @Test func streamedAnswerInTheViewMatchesARenderAtOnce() async throws {
        let folder = try TemporaryFolder()
        for (number, answer) in ChatRendererTests.answers.enumerated() {
            let session = ChatSession(root: folder.url, launcher: WindowFixture.noClaude)
            let chat = ChatViewController(session: session, model: ProjectModel(folder: folder.url))
            _ = chat.view
            let id = "m\(number)"
            var sent = answer.startIndex
            while sent < answer.endIndex {
                let next = answer.index(sent, offsetBy: 23, limitedBy: answer.endIndex) ?? answer.endIndex
                session.receive(.stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .text(index: 0, String(answer[sent..<next])))))
                chat.frameTick()
                sent = next
            }
            session.receive(.assistant(AssistantBlock(messageID: id, block: .text(answer), parentToolUseID: nil, isSynthetic: false,
                                                      isAborted: false, error: nil, apiError: nil)))
            chat.frameTick()
            let item = try #require(session.transcript.items.first)
            #expect(item.content == .text(answer, streaming: false))
            let whole = ChatRenderer(root: folder.url).render(item)
            let storage = chat.textView.conversation
            #expect(storage.isEqual(to: whole), "\(answer.prefix(30))")
        }
    }

    @Test func largeAnswersReachTheViewFromTheBackground() async throws {
        let folder = try TemporaryFolder()
        for (name, answer) in ChatRendererTests.largeAnswers() where ["one table", "one code block"].contains(name) {
            let session = ChatSession(root: folder.url, launcher: WindowFixture.noClaude)
            let chat = ChatViewController(session: session, model: ProjectModel(folder: folder.url))
            _ = chat.view
            let id = "m-\(name)"
            let short = String(answer.prefix(20_000))
            var sent = short.startIndex
            while sent < short.endIndex {
                let next = short.index(sent, offsetBy: 400, limitedBy: short.endIndex) ?? short.endIndex
                session.receive(.stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .text(index: 0, String(short[sent..<next])))))
                chat.frameTick()
                try? await Task.sleep(for: .milliseconds(5))
                sent = next
            }
            // The view catches up with the streamed text through background results.
            let streamed = ChatMarkdown.render(short, streaming: true)
            #expect(await waitUntil(20) { chat.textView.conversation.isEqual(to: streamed) }, "\(name) while streaming")
            session.receive(.assistant(AssistantBlock(messageID: id, block: .text(short), parentToolUseID: nil, isSynthetic: false,
                                                      isAborted: false, error: nil, apiError: nil)))
            let whole = ChatMarkdown.render(short, streaming: false)
            #expect(await waitUntil(20) { chat.textView.conversation.isEqual(to: whole) }, "\(name) complete")
        }
    }

    @Test func oneClockIsPausedBetweenChanges() async throws {
        let folder = try TemporaryFolder()
        let session = ChatSession(root: folder.url, launcher: WindowFixture.noClaude)
        let chat = ChatViewController(session: session, model: ProjectModel(folder: folder.url))
        _ = chat.view
        #expect(!chat.isFrameClockRunning)
        func delta(_ text: String) {
            session.receive(.stream(StreamUpdate(messageID: "m", parentToolUseID: nil, event: .text(index: 0, text))))
        }
        delta("one ")
        let link = try #require(chat.displayLink)
        let timer = try #require(chat.fallback)
        #expect(chat.isFrameClockRunning && !link.isPaused)
        chat.frameTick()
        #expect(!chat.isFrameClockRunning)
        #expect(chat.displayLink === link && link.isPaused)
        #expect(chat.fallback === timer && timer.isValid && timer.fireDate > Date().addingTimeInterval(3_600))
        delta("two")
        #expect(chat.displayLink === link && !link.isPaused)
        #expect(chat.fallback === timer && timer.fireDate < Date().addingTimeInterval(1))
        chat.frameTick()
        #expect(chat.textView.string.hasPrefix("one two"))
    }

    @Test func clockStopsWhenIdle() async throws {
        let probe = try ChatProbe("01_plain_text")
        defer { probe.tearDown() }
        probe.send("Hi")
        #expect(await waitUntil { probe.chat.session.transcript.items.contains { if case .footer = $0.content { true } else { false } } })
        // The view follows the transcript on its own, and the clock then stops.
        #expect(await waitUntil { !probe.chat.isFrameClockRunning })
        let items = probe.chat.session.transcript.items
        #expect(items.allSatisfy { probe.chat.textView.range(ofItem: $0.id) != nil })
        guard case .footer(let milliseconds, _)? = items.last?.content else {
            Issue.record("no footer last")
            return
        }
        #expect(probe.text.contains(ChatRenderer.duration(milliseconds)))
    }

    @Test func fileLinkOpensTheDiff() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.git(["init", "-q", "-b", "main"])
        fixture.write("listed.txt", "one\n")
        fixture.write("other.txt", "two\n")
        fixture.git(["add", "."])
        fixture.git(["commit", "-q", "-m", "start"])
        fixture.write("listed.txt", "one changed\n")
        let controller = fixture.open(command: nil)
        let model = controller.model
        #expect(await waitUntil { model.files.map(\.path) == ["listed.txt"] })
        #expect(await waitUntil { controller.chat.hasFocus })

        controller.chat.textView.clicked(onLink: ChatLink.url(.openFile(path: "listed.txt")), at: 0)
        #expect(model.selection?.path == "listed.txt")
        #expect(model.lineRequest == nil)
        #expect(controller.chat.hasFocus)

        controller.chat.textView.clicked(onLink: ChatLink.url(.openFile(path: "other.txt")), at: 0)
        #expect(model.lineRequest?.path == "other.txt")
        #expect(model.selection?.path == "other.txt")
        await pump(0.3)
        #expect(controller.chat.hasFocus)
    }

    @Test func toggleExpandsAToolLine() async throws {
        let probe = try ChatProbe("07_readonly_bash_needs_no_permission")
        defer { probe.tearDown() }
        probe.send("List the files")
        func toolItem() -> ChatItem? {
            probe.chat.session.transcript.items.first { if case .tools = $0.content { true } else { false } }
        }
        #expect(await waitUntil {
            if case .tools(let calls)? = toolItem()?.content { calls.first?.result != nil } else { false }
        })
        guard let item = toolItem(), case .tools(let calls) = item.content, let result = calls.first?.result, !result.isEmpty else {
            Issue.record("no tool line")
            return
        }
        let shown = result
        let title = ToolSummary.group(calls, root: probe.chat.session.transcript.root)
        #expect(await waitUntil { probe.text.contains(title) && probe.text.contains("Done.") })
        #expect(!probe.text.contains(shown))

        probe.chat.textView.clicked(onLink: ChatLink.url(.toggle(itemID: item.id)), at: 0)
        #expect(probe.chat.session.transcript.items.first { $0.id == item.id }?.isExpanded == true)
        #expect(await waitUntil { probe.text.contains(shown) })

        probe.chat.textView.clicked(onLink: ChatLink.url(.toggle(itemID: item.id)), at: 0)
        #expect(probe.chat.session.transcript.items.first { $0.id == item.id }?.isExpanded == false)
        #expect(await waitUntil { !probe.text.contains(shown) })
    }

    @Test func rendererEndsEveryItemWithANewline() {
        let renderer = ChatRenderer(root: URL(fileURLWithPath: "/tmp/project", isDirectory: true))
        let contents: [ChatItemContent] = [
            .user("hi", queued: true), .text("Hello", streaming: true), .thinking("hmm", streaming: false),
            .tools([ToolCall(id: "t", name: "Bash", input: .object(["command": .string("ls")]), status: .succeeded, result: "a", details: nil, children: [])]),
            .note(.info, "note"), .error(.api, "boom"), .divider("New conversation"), .footer(durationMs: 4_200, sessionCostUSD: 0.01),
        ]
        for (index, content) in contents.enumerated() {
            let text = renderer.render(ChatItem(id: index, content: content, isExpanded: false)).string
            #expect(text.hasSuffix("\n"))
        }
        let queued = renderer.render(ChatItem(id: 0, content: .user("hi", queued: true), isExpanded: false)).string
        #expect(queued.contains("Queued"))
        let footer = renderer.render(ChatItem(id: 0, content: .footer(durationMs: 4_200, sessionCostUSD: nil), isExpanded: false)).string
        #expect(footer == "4.2 s\n")
    }

    @Test func linksParse() {
        #expect(ChatLink(URL(string: "vibediff-chat://toggle/12")!) == .toggle(itemID: 12))
        #expect(ChatLink(URL(string: "vibediff-chat://open?path=src/a%20b.ts")!) == .openFile(path: "src/a b.ts"))
        #expect(ChatLink(URL(string: "https://example.com")!) == .web(URL(string: "https://example.com")!))
        #expect(ChatLink(URL(string: "file:///etc/passwd")!) == nil)
        #expect(ChatLink.url(.toggle(itemID: 3)).absoluteString == "vibediff-chat://toggle/3")
        #expect(ChatLink(ChatLink.url(.openFile(path: "a b/c&d.ts"))) == .openFile(path: "a b/c&d.ts"))
    }
}
