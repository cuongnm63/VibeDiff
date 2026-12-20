import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

/// A transcript whose every batch of changes is checked against the items before and after it.
struct CheckedTranscript {
    var transcript: ChatTranscript

    var contents: [ChatItemContent] { transcript.items.map(\.content) }

    @discardableResult
    mutating func change(_ body: (inout ChatTranscript) -> [ChatChange]) -> [ChatChange] {
        let before = transcript.items.map(\.id)
        let changes = body(&transcript)
        Self.check(before: before, changes: changes, after: transcript.items)
        return changes
    }

    /// Replays the changes on the old ids: inserted slots must hold new items, the others the same items as before.
    static func check(before: [Int], changes: [ChatChange], after: [ChatItem]) {
        var slots: [Int?] = before
        for change in changes {
            switch change {
            case .inserted(let index):
                guard index <= slots.count else { Issue.record("inserted(\(index)) past \(slots.count)"); return }
                slots.insert(nil, at: index)
            case .removed(let index):
                guard index < slots.count else { Issue.record("removed(\(index)) past \(slots.count)"); return }
                slots.remove(at: index)
            case .updated(let index):
                guard index < slots.count else { Issue.record("updated(\(index)) past \(slots.count)"); return }
            }
        }
        #expect(slots.count == after.count)
        for (slot, item) in zip(slots, after) {
            if let slot { #expect(slot == item.id) } else { #expect(!before.contains(item.id)) }
        }
    }
}

/// A checked transcript fed from a recording, with the recording's project folder as root.
struct TranscriptReplay {
    let fixture: Fixture
    var checked: CheckedTranscript

    init(_ name: String) throws {
        fixture = try Fixture(name)
        let folder = fixture.json(1)["cwd"]?.stringValue ?? "/Users/user/projects"
        checked = CheckedTranscript(transcript: ChatTranscript(root: URL(fileURLWithPath: folder, isDirectory: true)))
    }

    var transcript: ChatTranscript { checked.transcript }
    var contents: [ChatItemContent] { checked.contents }

    mutating func feed(_ lines: ClosedRange<Int>) {
        for output in fixture.outputs where lines.contains(output.number) {
            change { $0.apply(output.message) }
        }
    }

    @discardableResult
    mutating func change(_ body: (inout ChatTranscript) -> [ChatChange]) -> [ChatChange] {
        checked.change(body)
    }
}

func number(_ value: JSONValue?) -> Double? {
    if case .number(let number)? = value { number } else { nil }
}

struct ChatTranscriptTests {
    private static func footer(_ fixture: Fixture, _ line: Int) -> ChatItemContent {
        let result = fixture.json(line)
        let cost = number(result["total_cost_usd"]) ?? 0
        return .footer(durationMs: Int(number(result["duration_ms"]) ?? -1), sessionCostUSD: cost > 0 ? cost : nil)
    }

    private static func tools(_ content: ChatItemContent?) -> [ToolCall]? {
        if case .tools(let calls)? = content { calls } else { nil }
    }

    private static func cards(_ contents: [ChatItemContent]) -> [CardState] {
        contents.compactMap { if case .card(_, let state) = $0 { state } else { nil } }
    }

    @Test func plainTurns() throws {
        var replay = try TranscriptReplay("01_plain_text")
        replay.feed(1...12)
        #expect(replay.contents == [
            .text("ok", streaming: false), Self.footer(replay.fixture, 6),
            .text("ok", streaming: false), Self.footer(replay.fixture, 10),
        ])
    }

    @Test func streamsThenSettles() throws {
        var replay = try TranscriptReplay("02_partial_messages_thinking")
        replay.feed(1...10)
        #expect(replay.contents == [.thinking("The user wants ok.", streaming: true)])
        replay.feed(11...15)
        #expect(replay.contents == [.thinking("The user wants ok.", streaming: false), .text("ok", streaming: true)])
        replay.feed(16...20)
        #expect(replay.contents == [
            .thinking("The user wants ok.", streaming: false), .text("ok", streaming: false), Self.footer(replay.fixture, 20),
        ])
    }

    @Test func toolLifecycle() throws {
        var replay = try TranscriptReplay("04_tool_permission_allowed")
        replay.feed(1...14)
        let running = try #require(Self.tools(replay.contents.last))
        #expect(running.map(\.name) == ["Write"])
        #expect(running.map(\.status) == [.running])
        #expect(running[0].id == "toolu_78d4b57280654df8af3b")
        #expect(ToolSummary.make(name: running[0].name, input: running[0].input, root: replay.transcript.root).title == "Write a.txt")

        replay.feed(15...18)
        guard case .card(let request, .open)? = replay.contents.last else {
            Issue.record("no open card: \(replay.contents)")
            return
        }
        #expect(request.requestID == "8455f9b9-0569-48e3-8643-3ef76d13e5f7")

        replay.feed(19...20)
        let done = try #require(Self.tools(replay.contents[1]))
        #expect(done[0].status == .succeeded)
        #expect(done[0].result?.hasPrefix("File created successfully at: a.txt") == true)
        #expect(done[0].details?["type"] == .string("create"))

        replay.feed(21...33)
        #expect(replay.contents.count == 5)
        #expect(replay.contents[0] == .text("Writing the file.", streaming: false))
        #expect(Self.tools(replay.contents[1]) != nil)
        #expect(Self.cards(replay.contents) == [.open])
        #expect(replay.contents[3] == .text("Done.", streaming: false))
        #expect(replay.contents[4] == Self.footer(replay.fixture, 30))
    }

    @Test func callsInARowAreAGroup() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        func use(_ id: String, _ name: String, message: String = "msg_1") -> IncomingMessage {
            .assistant(AssistantBlock(messageID: message, block: .toolUse(id: id, name: name, input: .object(["file_path": "a.ts"])),
                                      parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil))
        }
        _ = transcript.apply(use("t1", "Read"))
        _ = transcript.apply(.toolResults([ToolResult(toolUseID: "t1", text: "1", isError: false, details: nil, notExecuted: false)], parentToolUseID: nil))
        #expect(transcript.apply(use("t2", "Read")) == [.updated(0)])
        _ = transcript.apply(use("t3", "Edit"))
        func say(_ block: ContentBlock) { _ = transcript.apply(.assistant(AssistantBlock(messageID: UUID().uuidString, block: block, parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil))) }
        // A thought that Claude Code keeps to itself is nothing to show, and no end of the group.
        say(.thinking(" \n"))
        _ = transcript.apply(use("t4", "Bash"))
        // An agent has messages of its own, and what is said stands between the calls.
        _ = transcript.apply(use("t5", "Agent"))
        _ = transcript.apply(use("t6", "Read"))
        say(.text("So:"))
        _ = transcript.apply(use("t7", "Read"))
        #expect(transcript.items.map { Self.tools($0.content)?.map(\.id) ?? [] } == [["t1", "t2", "t3", "t4"], ["t5"], ["t6"], [], ["t7"]])
        #expect(Self.tools(transcript.items[0].content)?.map(\.status) == [.succeeded, .running, .running, .running])
        #expect(transcript.toggleCall("t3") == [.updated(0)] && Self.tools(transcript.items[0].content)?.map(\.isExpanded) == [false, false, true, false] && transcript.toggleCall("x").isEmpty)
        // One that is open stays open in the group it becomes part of.
        _ = transcript.toggle(transcript.items[4].id)
        _ = transcript.apply(use("t8", "Edit"))
        #expect(Self.tools(transcript.items[4].content)?.map(\.isExpanded) == [true, false] && transcript.items[4].isExpanded)
    }

    @Test func deniedToolIsDenied() throws {
        var replay = try TranscriptReplay("05_tool_permission_denied")
        replay.feed(1...15)
        replay.change { $0.answered(requestID: "7162ca9b-7ae4-464f-b3c8-99734d791de6", .deny(message: "No"), summary: "Denied Bash") }
        replay.feed(16...17)
        let calls = replay.contents.compactMap(Self.tools).flatMap { $0 }
        #expect(calls.first { $0.name == "Write" }?.status == .succeeded)
        #expect(calls.first { $0.id == "toolu_3fcba871c0944b88b0a3" }?.status == .denied)
        #expect(Self.cards(replay.contents).contains(.answered("Denied Bash")))
    }

    @Test func failedToolIsFailed() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        _ = transcript.apply(.assistant(AssistantBlock(
            messageID: "m", block: .toolUse(id: "t", name: "Bash", input: .object(["command": "false"])),
            parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil)))
        _ = transcript.apply(.toolResults([ToolResult(toolUseID: "t", text: "Exit code 1", isError: true, details: nil, notExecuted: false)],
                                          parentToolUseID: nil))
        #expect(Self.tools(transcript.items.first?.content)?.map(\.status) == [.failed])
    }

    @Test func callsThatNeverRanAreDenied() throws {
        var interrupted = try TranscriptReplay("12_permission_pending_interrupt_and_eof")
        interrupted.feed(13...26)
        #expect(interrupted.contents.compactMap(Self.tools).flatMap { $0 }.map(\.status) == [.denied, .denied])

        var closed = try TranscriptReplay("12_permission_pending_interrupt_and_eof")
        closed.feed(31...40)
        #expect(closed.contents.compactMap(Self.tools).flatMap { $0 }.map(\.status) == [.denied])

        var noHost = try TranscriptReplay("06_no_permission_handler_auto_denied")
        noHost.feed(1...20)
        #expect(noHost.contents.compactMap(Self.tools).flatMap { $0 }.map(\.status).contains(.denied))
        #expect(!noHost.contents.contains { if case .note(.warning, _) = $0 { true } else { false } })
    }

    @Test func cancelRemovesTheCard() throws {
        var replay = try TranscriptReplay("12_permission_pending_interrupt_and_eof")
        replay.feed(1...16)
        #expect(Self.cards(replay.contents) == [.open])
        replay.feed(17...26)
        #expect(Self.cards(replay.contents).isEmpty)
        #expect(replay.contents.contains { if case .note(.interrupted, _) = $0 { true } else { false } })
    }

    @Test func queuedMessageRunsAfterTheCancel() throws {
        var replay = try TranscriptReplay("12_permission_pending_interrupt_and_eof")
        replay.feed(13...16)
        replay.change { $0.addUser("Reply with the word ok", queued: true) }
        replay.feed(21...26)
        #expect(replay.contents.last == .user("Reply with the word ok", queued: true))
        replay.change { $0.startNextQueued() }
        replay.feed(27...29)
        #expect(Self.cards(replay.contents).isEmpty)
        let bubble = try #require(replay.contents.firstIndex(of: .user("Reply with the word ok", queued: false)))
        #expect(replay.contents[bubble + 1] == .text("Done.", streaming: false))
        #expect(!replay.contents.contains(.user("Reply with the word ok", queued: true)))
    }

    @Test func queuedBubblesStayLast() {
        var replay = CheckedTranscript(transcript: ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app")))
        replay.change { $0.addUser("first", queued: false) }
        replay.change { $0.addUser("second", queued: true) }
        let text = IncomingMessage.assistant(AssistantBlock(
            messageID: "m", block: .text("answer"), parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil))
        #expect(replay.change { $0.apply(text) } == [.inserted(1)])
        #expect(replay.contents == [.user("first", queued: false), .text("answer", streaming: false), .user("second", queued: true)])
        #expect(replay.change { $0.startNextQueued() } == [.updated(2)])
        #expect(replay.change { $0.startNextQueued() } == [])
    }

    @Test func clearStartsANewSection() throws {
        var replay = try TranscriptReplay("15_slash_commands")
        replay.feed(50...50)
        #expect(replay.contents == [.divider("New conversation")])
    }

    @Test func notesAndErrors() throws {
        var slash = try TranscriptReplay("15_slash_commands")
        slash.feed(11...11)
        guard case .note(.commandOutput, let cost)? = slash.contents.last else {
            Issue.record("no command output: \(slash.contents)")
            return
        }
        #expect(cost.hasPrefix("Estimated cost:"))

        var compact = try TranscriptReplay("15_slash_commands")
        compact.feed(43...44)
        #expect(compact.transcript.items.count == 2)
        guard case .divider = compact.contents.first, case .note(.compacted, let summary)? = compact.contents.last else {
            Issue.record("no divider and summary: \(compact.contents)")
            return
        }
        #expect(summary.hasPrefix("This session is being continued"))
        #expect(compact.transcript.items.last?.isExpanded == false)

        var retries = try TranscriptReplay("19_error_api_500_retries")
        retries.feed(4...4)
        #expect(retries.contents == [.note(.retry, "Retrying (1 of 2)…")])
        let second = retries.fixture.message(5)
        #expect(retries.change { $0.apply(second) } == [.updated(0)])
        #expect(retries.contents == [.note(.retry, "Retrying (2 of 2)…")])
        retries.feed(6...6)
        guard case .error(.api, let text)? = retries.contents.last else {
            Issue.record("no API error: \(retries.contents)")
            return
        }
        #expect(text.hasPrefix("API Error: 500"))

        var login = try TranscriptReplay("20_error_not_logged_in")
        login.feed(4...4)
        #expect(login.contents == [.error(.notLoggedIn, "Not logged in · Please run /login")])
    }

    @Test func subagentLinesNest() throws {
        var replay = try TranscriptReplay("17_background_subagent")
        replay.feed(1...10)
        let count = replay.transcript.items.count
        replay.feed(11...11)
        #expect(replay.transcript.items.count == count)
        let task = try #require(replay.contents.compactMap(Self.tools).flatMap { $0 }.first { $0.name == "Task" })
        #expect(task.children.map(\.content) == [.text("sub ok", streaming: false)])
    }

    @Test func capsToolPayloads() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        let huge = String(repeating: "é", count: 1_000_000)
        _ = transcript.apply(.assistant(AssistantBlock(
            messageID: "m", block: .toolUse(id: "t", name: "Write", input: .object(["file_path": "a", "content": .string(huge)])),
            parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil)))
        _ = transcript.apply(.toolResults([ToolResult(toolUseID: "t", text: huge, isError: false, details: .object(["content": .string(huge)]), notExecuted: false)],
                                          parentToolUseID: nil))
        let call = Self.tools(transcript.items.first?.content)?.first
        let result = call?.result ?? ""
        #expect(result.utf8.count <= ChatTranscript.payloadLimit + 64)
        #expect(result.hasSuffix("… 1.9 MB more not shown"))
        #expect((call?.input["content"]?.stringValue?.utf8.count ?? .max) <= ChatTranscript.payloadLimit + 64)
        #expect((call?.details?["content"]?.stringValue?.utf8.count ?? .max) <= ChatTranscript.payloadLimit + 64)
    }

    private static func encodedSize(_ value: JSONValue?) -> Int {
        value.flatMap { try? JSONEncoder().encode($0).count } ?? .max
    }

    @Test func capsWholeJSONPayloads() throws {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        let edits = JSONValue.array((0..<10_000).map { .object(["old_string": .string("old \($0)"), "new_string": .string("new \($0)")]) })
        _ = transcript.apply(.assistant(AssistantBlock(
            messageID: "m", block: .toolUse(id: "t", name: "MultiEdit", input: .object(["file_path": "a.ts", "edits": edits])),
            parentToolUseID: nil, isSynthetic: false, isAborted: false, error: nil, apiError: nil)))
        let lines = JSONValue.array((0..<100_000).map { .string("+line \($0)") })
        let patch = JSONValue.object(["structuredPatch": .array([.object(["oldStart": .number(1), "newStart": .number(1), "lines": lines])])])
        _ = transcript.apply(.toolResults([ToolResult(toolUseID: "t", text: "ok", isError: false, details: patch, notExecuted: false)], parentToolUseID: nil))

        let call = try #require(Self.tools(transcript.items.first?.content)?.first)
        #expect(Self.encodedSize(call.input) <= ChatTranscript.payloadLimit + 256)
        #expect(Self.encodedSize(call.details) <= ChatTranscript.payloadLimit + 256)
        #expect(call.input["file_path"] == "a.ts")
        let kept = try #require(call.details?["structuredPatch"]?.arrayValue?.first?["lines"]?.arrayValue)
        #expect(kept.first == "+line 0")
        #expect(kept.last?.stringValue?.hasSuffix("more not shown") == true)
    }

    @Test func closedCardsKeepOnlyWhatTheyShow() throws {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        let input = JSONValue.object(["file_path": "/Users/user/projects/app/a.txt", "content": .string(String(repeating: "x", count: 1_000_000))])
        for id in ["r1", "r2"] {
            _ = transcript.apply(.permissionRequest(PermissionRequest(
                requestID: id, toolName: "Write", displayName: "Write", input: input, description: "a.txt",
                suggestions: [.object(["type": "setMode", "mode": "acceptEdits", "destination": "session"])], blockedPath: nil, toolUseID: "t")))
        }
        _ = transcript.answered(requestID: "r1", .allow(input: input), summary: "Allowed Write a.txt")
        _ = transcript.closeOpenCards()
        let cards = transcript.items.compactMap { if case .card(let request, let state) = $0.content { (request, state) } else { nil } }
        #expect(cards.map(\.1) == [.answered("Allowed Write a.txt"), .unanswered])
        for (request, _) in cards {
            #expect(Self.encodedSize(request.input) < 1_000)
            #expect(request.suggestions.isEmpty)
            #expect(request.description == "a.txt")
            #expect(ToolSummary.make(name: request.toolName, input: request.input, root: transcript.root).title == "Write a.txt")
        }
    }

    @Test func streamedTextGrowsInPlace() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        let piece = String(repeating: "x", count: 100)
        let started = ContinuousClock.now
        for _ in 0..<50_000 {
            _ = transcript.apply(.stream(StreamUpdate(messageID: "m", parentToolUseID: nil, event: .text(index: 0, piece))))
        }
        #expect(ContinuousClock.now - started < .seconds(1))
        guard case .text(let text, streaming: true)? = transcript.items.first?.content else {
            Issue.record("no streaming text")
            return
        }
        #expect(text.utf8.count == 5_000_000)
    }

    @Test func unstartedMessagesOfAnEndedProcessAreNotSentAndCanBeQueuedAgain() {
        var checked = CheckedTranscript(transcript: ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app")))
        checked.change { $0.addUser("one", queued: false) }
        checked.change { $0.addUser("two", queued: false) }
        checked.change { $0.addUser("three", queued: true) }
        let unstarted = checked.transcript.items.dropFirst().map(\.id)
        #expect(checked.change { $0.markNotSent(unstarted) } == [.updated(1), .updated(2)])
        // Later items go below them.
        checked.change { $0.add(.note(.warning, "later")) }
        #expect(checked.contents == [.user("one", queued: false), .notSent("two"), .notSent("three"), .note(.warning, "later")])

        let ids = checked.transcript.items.filter { if case .notSent = $0.content { true } else { false } }.map(\.id)
        var texts: [String] = []
        for id in ids {
            checked.change { transcript in
                guard let (text, _, changes) = transcript.requeue(itemID: id) else { return [] }
                texts.append(text)
                return changes
            }
        }
        #expect(texts == ["two", "three"])
        #expect(checked.contents == [.user("one", queued: false), .note(.warning, "later"), .user("two", queued: true), .user("three", queued: true)])
        #expect(checked.change { $0.startNextQueued() } == [.updated(2)])
    }

    @Test func unreadableLinesShareOneNotePerTurn() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/app"))
        _ = transcript.apply(.unreadable("one"))
        #expect(transcript.apply(.unreadable("two")) == [.updated(0)])
        #expect(transcript.items.map(\.content) == [.note(.unreadable, "one\ntwo")])
    }

    @Test func toggleExpands() throws {
        var replay = try TranscriptReplay("04_tool_permission_allowed")
        replay.feed(1...14)
        let item = try #require(replay.transcript.items.last)
        #expect(!item.isExpanded)
        #expect(replay.change { $0.toggle(item.id) } == [.updated(1)])
        #expect(replay.transcript.items.last?.isExpanded == true)
        #expect(replay.change { $0.toggle(999) } == [])
    }

    @Test func closesOpenCards() throws {
        var replay = try TranscriptReplay("04_tool_permission_allowed")
        replay.feed(1...18)
        #expect(replay.change { $0.closeOpenCards() } == [.updated(2)])
        #expect(Self.cards(replay.contents) == [.unanswered])
    }

    @Test func unknownChangesNothing() throws {
        var replay = try TranscriptReplay("01_plain_text")
        replay.feed(1...6)
        let items = replay.transcript.items
        #expect(replay.change { $0.apply(.unknown("x")) } == [])
        #expect(replay.transcript.items == items)
    }
}
