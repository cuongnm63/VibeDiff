import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@MainActor
final class SessionProbe {
    let folder: TemporaryFolder
    let fake: FakeClaude?
    let session: ChatSession
    var busyLog: [Bool] = []

    convenience init(_ fake: FakeClaude, launchDelay: Duration = .zero) throws {
        let folder = try TemporaryFolder()
        let claude = try fake.install(in: folder.url)
        self.init(folder: folder, fake: fake, executable: claude, launchDelay: launchDelay)
    }

    init(folder: TemporaryFolder, fake: FakeClaude?, executable: URL, launchDelay: Duration = .zero) {
        self.folder = folder
        self.fake = fake
        let root = folder.url
        session = ChatSession(root: root) { launchSession in
            if launchDelay > .zero { try? await Task.sleep(for: launchDelay) }
            return ClaudeLaunch.prepare(folder: root, session: launchSession, environment: ["PATH": "/usr/bin:/bin"], claudePath: executable.path)
        }
        session.onStateChange = { [unowned self] in
            if busyLog.last != session.isBusy { busyLog.append(session.isBusy) }
        }
    }

    var received: [JSONValue] { (try? fake?.received(in: folder.url)) ?? [] }
    var contents: [ChatItemContent] { session.transcript.items.map(\.content) }

    func finish() async {
        session.connection?.closeInput()
        #expect(await eventually { self.session.state == .ended })
    }
}

@MainActor
struct ChatSessionTests {
    @Test func sendsInitializeThenTheMessage() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("01_plain_text")))
        probe.session.start()
        #expect(probe.session.state == .starting)
        probe.session.send("hi")
        #expect(probe.contents == [.user("hi", queued: false)])

        #expect(await eventually { probe.received.count == 2 })
        #expect(probe.received == [
            .object(["type": "control_request", "request_id": "req_1", "request": .object(["subtype": "initialize"])]),
            .object(["type": "user", "message": .object(["role": "user", "content": "hi"])]),
        ])
        #expect(probe.session.state == .running)
        #expect(probe.session.processID != nil)
        let arguments = try #require(try probe.fake?.arguments(in: probe.folder.url))
        #expect(arguments.dropLast().last == "--session-id")
        let id = try #require(arguments.last)
        #expect(UUID(uuidString: id) != nil && id == id.lowercased())

        #expect(await eventually { probe.session.sessionID == "0dfae4bf-d367-457c-aec7-50f62652a579" })
        await probe.finish()
        #expect(probe.session.processID == nil)
    }

    @Test func theRootIsTheFolderClaudeRunsIn() async throws {
        let folder = try TemporaryFolder()
        let claude = try FakeClaude(replaying: Fixture("01_plain_text")).install(in: folder.url.appendingPathComponent("fake"))
        let opened = folder.url.appendingPathComponent("sub", isDirectory: true)
        let session = ChatSession(root: opened) { launchSession in
            ClaudeLaunch.prepare(folder: folder.url, session: launchSession, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path)
        }
        #expect(session.transcript.root == opened)
        session.start()
        #expect(await eventually { session.state == .running })
        #expect(session.transcript.root == folder.url)
        session.connection?.closeInput()
        #expect(await eventually { session.state == .ended })
    }

    @Test func busyUntilTheResult() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("01_plain_text")))
        probe.session.start()
        #expect(!probe.session.isBusy)
        probe.session.send("Reply with the word ok")
        #expect(probe.session.isBusy)
        #expect(await eventually { !probe.session.isBusy })
        #expect(probe.contents.contains(.text("ok", streaming: false)))
        #expect(probe.busyLog == [false, true, false])
        await probe.finish()
    }

    @Test func allowSendsTheInputBack() async throws {
        let fixture = try Fixture("04_tool_permission_allowed")
        let probe = try SessionProbe(FakeClaude(replaying: fixture))
        probe.session.start()
        probe.session.send("[[WRITE]] Create a file a.txt containing hi")
        #expect(await eventually { probe.session.hasOpenCard })
        guard case .card(let request, .open)? = probe.contents.last else {
            Issue.record("no open card: \(probe.contents)")
            return
        }

        probe.session.answer(request.requestID, .allow(input: request.input), summary: "Allowed Write a.txt")
        #expect(!probe.session.hasOpenCard)
        #expect(await eventually { probe.received.count == 3 })
        #expect(probe.received.last == fixture.json(19))
        #expect(probe.contents.contains { if case .card(_, .answered("Allowed Write a.txt")) = $0 { true } else { false } })
        #expect(await eventually { !probe.session.isBusy })
        #expect(probe.contents.contains(.text("Done.", streaming: false)))
        await probe.finish()
    }

    @Test func queuesMessagesWhileBusy() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("13_queued_user_messages")))
        probe.session.start()
        probe.session.send("[[SLOW]] Write sixty words")
        #expect(await eventually { probe.session.sessionID == "e7e4e68e-51b5-42a5-8ac7-bd2dc6f9e630" })
        probe.session.send("Reply with the word ok")
        #expect(probe.contents.last == .user("Reply with the word ok", queued: true))

        #expect(await eventually { probe.contents.contains(.text("ok", streaming: false)) && !probe.session.isBusy })
        #expect(probe.busyLog == [false, true, false])
        let kinds = probe.contents.map { content -> String in
            switch content {
            case .user(let text, let queued): "user \(text) \(queued)"
            case .text(let text, _): text == "ok" ? "ok" : "words"
            case .footer: "footer"
            default: "other"
            }
        }
        #expect(kinds == ["user [[SLOW]] Write sixty words false", "words", "footer", "user Reply with the word ok false", "ok", "footer"])
        await probe.finish()
    }

    @Test func stopInterrupts() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("11_interrupt_streaming_turn")))
        probe.session.start()
        probe.session.send("[[SLOW]] Write sixty words")
        #expect(await eventually { probe.contents.contains { if case .text(_, streaming: true) = $0 { true } else { false } } })

        probe.session.stop()
        #expect(await eventually { probe.received.count == 3 })
        #expect(probe.received.last == .object(["type": "control_request", "request_id": "req_2", "request": .object(["subtype": "interrupt"])]))
        #expect(await eventually { !probe.session.isBusy })
        #expect(probe.contents.contains { if case .note(.interrupted, _) = $0 { true } else { false } })
        #expect(probe.contents.contains(.text("word0 word1 word2 word3 word4 ", streaming: false)))
        await probe.finish()
    }

    @Test func endsWhenTheProcessExits() async throws {
        let folder = try TemporaryFolder()
        let fixture = try Fixture("04_tool_permission_allowed")
        let output = [7, 18].compactMap { fixture.lines[$0 - 1].data }.map { $0 + Data("\n".utf8) }.reduce(Data(), +)
        try output.write(to: folder.url.appendingPathComponent("card.json"))
        let script = try folder.executable("claude", "#!/bin/sh\nread line\ncat \"$(dirname \"$0\")/card.json\"\nexit 3\n")
        let probe = SessionProbe(folder: folder, fake: nil, executable: script)

        probe.session.start()
        probe.session.send("hi")
        #expect(await eventually { probe.session.state == .ended })
        #expect(!probe.session.isBusy)
        #expect(!probe.session.hasOpenCard)
        #expect(probe.contents.contains { if case .card(_, .unanswered) = $0 { true } else { false } })
        #expect(probe.contents.contains(.text("Writing ", streaming: false)))
        #expect(probe.session.processID == nil)
    }

    @Test func queuesMessagesDuringATurnClaudeStarted() async throws {
        let subagent = try Fixture("17_background_subagent"), denied = try Fixture("05_tool_permission_denied")
        func lines(_ fixture: Fixture, _ numbers: [Int]) -> [String] {
            numbers.map { String(decoding: fixture.lines[$0 - 1].data ?? Data(), as: UTF8.self) }
        }
        let probe = try SessionProbe(FakeClaude(steps: [
            .init(output: lines(subagent, Array(3...9) + Array(11...15))),
            .init(output: lines(subagent, [16, 17, 15]) + lines(denied, [6, 7])),
        ]))
        probe.session.start()
        probe.session.send("[[TASK]] Use a subagent")
        // 17 #15: the turn Claude Code runs by itself after the background agent.
        #expect(await eventually { probe.session.turnIsOurs == false })
        #expect(!probe.session.isBusy)

        probe.session.send("Reply")
        #expect(probe.contents.last == .user("Reply", queued: true))
        #expect(probe.session.isBusy)
        #expect(await eventually { probe.contents.contains(.text("Done.", streaming: false)) && !probe.session.isBusy })
        let ok = try #require(probe.contents.firstIndex(of: .text("ok", streaming: false)))
        let bubble = try #require(probe.contents.firstIndex(of: .user("Reply", queued: false)))
        let done = try #require(probe.contents.lastIndex(of: .text("Done.", streaming: false)))
        #expect(ok < bubble && bubble < done)
        await probe.finish()
    }

    @Test func stopWhileStartingDropsTheMessage() async throws {
        let probe = try SessionProbe(FakeClaude(steps: [.init(output: [#"{"type":"system","subtype":"init","session_id":"s","model":"m"}"#])]),
                                     launchDelay: .milliseconds(200))
        probe.session.start()
        probe.session.send("hi")
        probe.session.stop()
        #expect(!probe.session.isBusy)
        #expect(probe.contents.last == .note(.interrupted, "Interrupted"))

        #expect(await eventually { probe.session.state == .running && probe.received.count == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(probe.received == [.object(["type": "control_request", "request_id": "req_1", "request": .object(["subtype": "initialize"])])])
        #expect(!probe.session.isBusy)
        await probe.finish()
    }

    @Test func notFoundEnds() async {
        let session = ChatSession(root: URL(fileURLWithPath: "/tmp")) { _ in .failure(.notFound) }
        session.start()
        #expect(await eventually { session.state == .ended })
        #expect(session.processID == nil)
    }
}
