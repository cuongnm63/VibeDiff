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
    private let launchLog = LaunchLog()
    /// Every session the launcher was asked for, in order.
    var launches: [ClaudeLaunch.Session] { launchLog.sessions }

    /// failedLaunches: how many launches find no `claude` before one succeeds.
    convenience init(_ fake: FakeClaude, launchDelay: Duration = .zero, failedLaunches: Int = 0) throws {
        let folder = try TemporaryFolder()
        let claude = try fake.install(in: folder.url)
        self.init(folder: folder, fake: fake, executable: claude, launchDelay: launchDelay, failedLaunches: failedLaunches)
    }

    init(folder: TemporaryFolder, fake: FakeClaude?, executable: URL, launchDelay: Duration = .zero, failedLaunches: Int = 0) {
        self.folder = folder
        self.fake = fake
        let root = folder.url
        let launchLog = self.launchLog
        session = ChatSession(root: root) { launchSession in
            launchLog.sessions.append(launchSession)
            if launchDelay > .zero { try? await Task.sleep(for: launchDelay) }
            if launchLog.sessions.count <= failedLaunches { return .failure(.notFound) }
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
final class LaunchLog {
    var sessions: [ClaudeLaunch.Session] = []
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

    @Test func readsInitialize() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("03_initialize_control_request")))
        #expect(!probe.session.hasInitialized)
        probe.session.start()
        #expect(await eventually { probe.session.hasInitialized })
        #expect(probe.session.commands.count == 49)
        #expect(probe.session.commands.first?.name == "compact")
        #expect(probe.session.models.count == 5)
        #expect(probe.session.models.map(\.value) == ["default", "opus", "fable", "sonnet", "haiku"])
        #expect(probe.session.permissionMode == .ask)
        await probe.finish()
    }

    @Test func anInitializeThatFailsIsExplained() async throws {
        let answers = [
            #"{"type":"control_response","response":{"subtype":"error","request_id":"req_1","error":"Unsupported control request subtype: initialize"}}"#,
            #"{"type":"control_response","response":{"subtype":"success","request_id":"req_1","response":{"models":"none"}}}"#,
        ]
        let notes = [
            "Slash commands, modes and models are not available: Unsupported control request subtype: initialize",
            "Slash commands, modes and models are not available: Claude Code's answer could not be read.",
        ]
        for (answer, note) in zip(answers, notes) {
            let probe = try SessionProbe(FakeClaude(steps: [], initialize: .init(output: [answer])))
            probe.session.start()
            #expect(await eventually { probe.contents.contains(.note(.warning, note)) })
            #expect(!probe.session.hasInitialized)
            await probe.finish()
        }
    }

    @Test func setsModeAndModel() async throws {
        let fixture = try Fixture("14_set_permission_mode_set_model")
        let probe = try SessionProbe(FakeClaude(replaying: fixture))
        probe.session.start()
        probe.session.send("Reply with the word ok")
        #expect(await eventually { probe.session.hasInitialized && !probe.session.isBusy && probe.session.model != nil })
        #expect(probe.session.model == "claude-haiku-5-5")
        #expect(probe.session.permissionMode == .ask)

        probe.session.setPermissionMode(.acceptEdits)
        #expect(await eventually { probe.received.count == 3 })
        #expect(probe.received.last?["type"] == fixture.json(6)["type"])
        #expect(probe.received.last?["request"] == fixture.json(6)["request"])
        #expect(await eventually { probe.session.permissionMode == .acceptEdits })

        probe.session.setModel("sonnet")
        #expect(await eventually { probe.received.count == 4 })
        #expect(probe.received.last?["request"] == fixture.json(8)["request"])
        // 14 #9: the status line that follows also reports the mode.
        #expect(await eventually { probe.session.model == "claude-sonnet-5-5" })
        #expect(probe.session.permissionMode == .acceptEdits)

        probe.session.receive(fixture.message(3))
        #expect(probe.session.model == "claude-haiku-5-5" && probe.session.permissionMode == .ask)
        probe.session.receive(fixture.message(9))
        #expect(probe.session.permissionMode == .acceptEdits)
        probe.session.receive(fixture.message(15))
        #expect(probe.session.model == "claude-sonnet-5-5")
        await probe.finish()
    }

    @Test func beginsWithWhatWasChosenLast() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("03_initialize_control_request")))
        probe.session.wantedMode = .acceptEdits
        probe.session.wantedModel = "sonnet"
        probe.session.start()
        probe.session.send("hi")
        #expect(await eventually { probe.received.count == 4 })
        // Before the message, so that it is already answered with them.
        #expect(probe.received.map { $0["request"]?["subtype"]?.stringValue ?? $0["type"]?.stringValue } == ["initialize", "set_permission_mode", "set_model", "user"])
        #expect(probe.received[1]["request"]?["mode"]?.stringValue == "acceptEdits" && probe.received[2]["request"]?["model"]?.stringValue == "sonnet")
        await probe.finish()
    }

    @Test func neverSetsAModeThatAllowsEverything() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("03_initialize_control_request")))
        probe.session.start()
        #expect(await eventually { probe.session.hasInitialized })
        probe.session.setPermissionMode(PermissionMode(rawValue: "bypassPermissions"))
        probe.session.setPermissionMode(PermissionMode(rawValue: "dontAsk"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(probe.received.count == 1)
        probe.session.setPermissionMode(.auto)
        #expect(await eventually { probe.received.last?["request"]?["mode"] == .string("auto") })
        await probe.finish()
    }

    @Test func answersQuestions() throws {
        let fixture = try Fixture("09_ask_user_question")
        guard case .permissionRequest(let request) = fixture.message(5) else {
            Issue.record("09 #5 is not a question")
            return
        }
        let answer = QuestionAnswers.answer(request, choices: ["Which color?": ["Blue"]])
        let line = try OutgoingMessage.answer(requestID: request.requestID, answer).line()
        #expect(try JSONDecoder().decode(JSONValue.self, from: line) == fixture.json(6))

        let both = QuestionAnswers.answer(request, choices: ["Which color?": ["Red", "Blue"]])
        guard case .allow(let input, nil) = both else {
            Issue.record("not an allow: \(both)")
            return
        }
        #expect(input["answers"] == .object(["Which color?": .string("Red, Blue")]))
        #expect(input["questions"] == request.input["questions"])
    }

    @Test func notFound() async {
        let session = ChatSession(root: URL(fileURLWithPath: "/tmp")) { _ in .failure(.notFound) }
        session.start()
        #expect(await eventually { session.state == .ended })
        #expect(session.problem == .claudeNotFound)
        #expect(session.processID == nil)
    }

    @Test func aProcessThatCannotStartIsAProblem() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.executable("claude", "#!/no/such/interpreter\n")
        let probe = SessionProbe(folder: folder, fake: nil, executable: script)
        probe.session.start()
        #expect(await eventually { probe.session.state == .ended })
        guard case .failedToStart(let reason)? = probe.session.problem else {
            Issue.record("no failedToStart: \(String(describing: probe.session.problem))")
            return
        }
        #expect(!reason.isEmpty && !reason.contains("POSIXError"))
    }

    @Test func notLoggedInRestartsOnTheNextSend() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("20_error_not_logged_in")))
        probe.session.start()
        probe.session.send("Reply with the word ok")
        #expect(await eventually { probe.session.problem == .notLoggedIn })
        #expect(await eventually { !probe.session.isBusy })
        let first = probe.session.processID

        #expect(probe.session.send("again"))
        #expect(probe.session.problem == nil)
        #expect(await eventually { probe.launches.count == 2 })
        #expect(probe.launches.last == .resume(id: "5e244898-c12a-4199-bc18-649aa330ca3f"))
        #expect(await eventually { probe.session.state == .running && probe.session.processID != first })
        #expect(await eventually { probe.received.last == .object(["type": "user", "message": .object(["role": "user", "content": "again"])]) })
        await probe.finish()
    }

    @Test func expiredLoginText() async throws {
        let line = #"{"type":"result","subtype":"success","is_error":true,"session_id":"s","result":"Failed to authenticate: OAuth session expired and could not be refreshed"}"#
        let probe = try SessionProbe(FakeClaude(steps: [.init(output: [#"{"type":"system","subtype":"init","session_id":"s","model":"m"}"#, line])]))
        probe.session.start()
        probe.session.send("hi")
        #expect(await eventually { probe.session.problem == .notLoggedIn })
        await probe.finish()
        #expect(probe.session.problem == .notLoggedIn)
    }

    @Test func aLoginResultTextIsNotLoggedIn() async throws {
        let fixture = try Fixture("20_error_not_logged_in")
        let probe = try SessionProbe(FakeClaude(steps: []))
        probe.session.receive(fixture.message(5))
        #expect(probe.session.problem == .notLoggedIn)
    }

    @Test func onlyRunLoginMeansNotLoggedIn() throws {
        let probe = try SessionProbe(FakeClaude(steps: []))
        func result(_ text: String) -> IncomingMessage {
            .turnFinished(TurnResult(sessionID: "s", isError: true, text: text, terminalReason: nil, durationMs: nil,
                                     totalCostUSD: nil, errors: [], startupFailureReason: nil))
        }
        probe.session.receive(result("The page example.com/login-help could not be fetched."))
        #expect(probe.session.problem == nil)
        probe.session.receive(result("Not logged in · Please run /login"))
        #expect(probe.session.problem == .notLoggedIn)
    }

    @Test func tryAgainAfterTheProcessEndedRestartsFirst() async throws {
        let fixture = try Fixture("19_error_api_500_retries")
        let turn = (3...7).map { String(decoding: fixture.lines[$0 - 1].data ?? Data(), as: UTF8.self) }
        let probe = try SessionProbe(FakeClaude(steps: [.init(output: turn, exitCode: 1)]))
        probe.session.start()
        probe.session.send("[[E500]] Reply with the word ok")
        #expect(await eventually { probe.session.state == .ended })
        let error = try #require(probe.session.transcript.items.last { if case .error(.api, _) = $0.content { true } else { false } })

        probe.session.tryAgain(error.id)
        #expect(probe.launches.count == 2 || probe.session.state == .starting)
        #expect(await eventually { probe.launches.count == 2 })
        #expect(probe.launches.last == .resume(id: "2d725202-26e2-4cac-bcd0-723abec333d2"))
        let users = { probe.received.filter { $0["type"] == "user" }.compactMap { $0["message"]?["content"]?.stringValue } }
        #expect(await eventually { users() == ["[[E500]] Reply with the word ok", "[[E500]] Reply with the word ok"] })
    }

    /// A fake whose process ends when the second message arrives, while the first one's turn runs.
    private func queuedThenCrash() throws -> SessionProbe {
        let plain = try Fixture("01_plain_text")
        let initLine = String(decoding: plain.lines[3].data ?? Data(), as: UTF8.self)
        return try SessionProbe(FakeClaude(steps: [.init(output: [initLine]), .init(exitCode: 1)]))
    }

    @Test func aQueuedMessageOfAStoppedProcessIsNotSent() async throws {
        let probe = try queuedThenCrash()
        probe.session.start()
        probe.session.send("one")
        #expect(await eventually { probe.session.turnIsOurs == true })
        probe.session.send("two")
        #expect(probe.contents.last == .user("two", queued: true))
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.contents == [.user("one", queued: false), .notSent("two")])
        #expect(!probe.session.isBusy)
    }

    @Test func aQueuedMessageIsSentAfterRestart() async throws {
        let probe = try queuedThenCrash()
        probe.session.start()
        probe.session.send("one")
        #expect(await eventually { probe.session.turnIsOurs == true })
        probe.session.send("two")
        #expect(await eventually { probe.session.state == .ended })

        probe.session.restart()
        #expect(probe.contents == [.user("one", queued: false), .user("two", queued: true)])
        #expect(probe.session.isBusy)
        let users = { probe.received.filter { $0["type"] == "user" }.compactMap { $0["message"]?["content"]?.stringValue } }
        #expect(await eventually { users() == ["one", "two", "two"] })
        // 01 #4 starts its turn in the new process.
        #expect(await eventually { probe.contents == [.user("one", queued: false), .user("two", queued: false)] })
        await probe.finish()
    }

    @Test func aMessageSentWhileStartingIsSentAfterAFailedLaunch() async throws {
        let probe = try SessionProbe(FakeClaude(steps: [.init()]), failedLaunches: 1)
        probe.session.start()
        probe.session.send("one")
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.session.problem == .claudeNotFound)
        #expect(probe.contents == [.notSent("one")])
        #expect(!probe.session.isBusy)

        probe.session.restart()
        #expect(probe.contents == [.user("one", queued: true)])
        let users = { probe.received.filter { $0["type"] == "user" }.compactMap { $0["message"]?["content"]?.stringValue } }
        #expect(await eventually { users() == ["one"] })
        await probe.finish()
    }

    @Test func messagesSentWhileStartingKeepTheirOrderAfterAFailedLaunch() async throws {
        let probe = try SessionProbe(FakeClaude(steps: [.init(), .init()]), failedLaunches: 1)
        probe.session.start()
        probe.session.send("A")
        probe.session.send("B")
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.contents == [.notSent("A"), .notSent("B")])

        probe.session.restart()
        #expect(probe.contents == [.user("A", queued: true), .user("B", queued: true)])
        let users = { probe.received.filter { $0["type"] == "user" }.compactMap { $0["message"]?["content"]?.stringValue } }
        #expect(await eventually { users() == ["A", "B"] })
        await probe.finish()
    }

    @Test func crashOffersResume() async throws {
        let plain = try Fixture("01_plain_text")
        let turn = [4, 5, 6].map { String(decoding: plain.lines[$0 - 1].data ?? Data(), as: UTF8.self) }
        let probe = try SessionProbe(FakeClaude(steps: [.init(output: turn, errors: ["boom", "it broke"], exitCode: 1)]))
        probe.session.start()
        probe.session.send("Reply with the word ok")
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.session.problem == .stopped(exitCode: 1, errorOutput: "boom\nit broke"))

        probe.session.restart()
        #expect(probe.session.problem == nil)
        #expect(await eventually { probe.launches.count == 2 })
        #expect(probe.launches.last == .resume(id: "0dfae4bf-d367-457c-aec7-50f62652a579"))
        await probe.finish()
    }

    @Test func aSignalIsAStopWithoutExitCode() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.executable("claude", "#!/bin/sh\nkill -KILL $$\n")
        let probe = SessionProbe(folder: folder, fake: nil, executable: script)
        probe.session.start()
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.session.problem == .stopped(exitCode: nil, errorOutput: ""))
    }

    @Test func crashBeforeAnyTurnStartsFresh() async throws {
        let probe = try SessionProbe(FakeClaude(start: .init(errors: ["no"], exitCode: 2), steps: []))
        probe.session.start()
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.session.problem == .stopped(exitCode: 2, errorOutput: "no"))
        let first = try #require(probe.launches.first)

        probe.session.restart()
        #expect(await eventually { probe.launches.count == 2 })
        guard case .new(let id) = probe.launches.last, case .new(let firstID) = first else {
            Issue.record("not new: \(probe.launches)")
            return
        }
        #expect(id != firstID)
    }

    @Test func missingResumeTargetStartsFresh() async throws {
        let fixture = try Fixture("18_resume_continue_missing")
        let text = { (number: Int) in String(decoding: fixture.lines[number - 1].data ?? Data(), as: UTF8.self) }
        let missing = try TemporaryFolder(), fresh = try TemporaryFolder()
        let failing = try FakeClaude(start: .init(output: [text(27)], errors: [text(26)], exitCode: 1), steps: []).install(in: missing.url)
        let replay = try FakeClaude(replaying: Fixture("01_plain_text"))
        let working = try replay.install(in: fresh.url)
        let log = LaunchLog()
        let session = ChatSession(root: fresh.url) { launch in
            log.sessions.append(launch)
            let claude = if case .resume = launch { failing } else { working }
            return ClaudeLaunch.prepare(folder: fresh.url, session: launch, environment: ["PATH": "/usr/bin:/bin"], claudePath: claude.path)
        }
        session.start(.resume(id: "99999999-2222-4333-8444-555555555555"))
        session.send("hi")
        #expect(await eventually { log.sessions.count == 2 })
        guard case .new(let id) = log.sessions.last else {
            Issue.record("not new: \(log.sessions)")
            return
        }
        #expect(session.sessionID == id)
        let contents = { session.transcript.items.map(\.content) }
        #expect(contents().contains(.note(.warning, "The earlier conversation could not be found. This is a new one.")))
        #expect(!contents().contains { if case .footer = $0 { true } else { false } })
        #expect(session.problem == nil)
        // The message written to the failed process goes to the new one.
        let hi = JSONValue.object(["type": "user", "message": .object(["role": "user", "content": "hi"])])
        #expect(await eventually { ((try? replay.received(in: fresh.url)) ?? []).contains(hi) })
        #expect(await eventually { contents().contains(.text("ok", streaming: false)) && !session.isBusy })
        session.connection?.closeInput()
        #expect(await eventually { session.state == .ended })
    }

    @Test func apiErrorTryAgainResends() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("19_error_api_500_retries")))
        probe.session.start()
        probe.session.send("[[E500]] Reply with the word ok")
        #expect(await eventually { !probe.session.isBusy && probe.session.transcript.items.contains { if case .error(.api, _) = $0.content { true } else { false } } })
        let error = try #require(probe.session.transcript.items.last { if case .error(.api, _) = $0.content { true } else { false } })

        probe.session.tryAgain(error.id)
        let users = { probe.received.filter { $0["type"] == "user" }.compactMap { $0["message"]?["content"]?.stringValue } }
        #expect(await eventually { users() == ["[[E500]] Reply with the word ok", "[[E500]] Reply with the word ok"] })
        #expect(probe.contents.filter { $0 == .user("[[E500]] Reply with the word ok", queued: false) }.count == 2)
        await probe.finish()
    }

    @Test func unreadableOutputIsOneNotePerTurn() async throws {
        let plain = try Fixture("01_plain_text")
        let line = { (number: Int) in String(decoding: plain.lines[number - 1].data ?? Data(), as: UTF8.self) }
        let probe = try SessionProbe(FakeClaude(steps: [
            .init(output: [line(4), "garbage one", line(5), "garbage two", "garbage three", line(6)]),
            .init(output: [line(8), "garbage four", line(10)]),
        ]))
        probe.session.start()
        probe.session.send("one")
        #expect(await eventually { !probe.session.isBusy && probe.contents.contains(.text("ok", streaming: false)) })
        probe.session.send("two")
        #expect(await eventually { !probe.session.isBusy && probe.contents.contains(.note(.unreadable, "garbage four")) })
        let notes = probe.contents.filter { if case .note(.unreadable, _) = $0 { true } else { false } }
        #expect(notes == [.note(.unreadable, "garbage one\ngarbage two\ngarbage three"), .note(.unreadable, "garbage four")])
        await probe.finish()
    }

    @Test func shutdownInterruptsThenClosesInput() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("11_interrupt_streaming_turn")))
        probe.session.start()
        probe.session.send("[[SLOW]] Write sixty words")
        #expect(await eventually { probe.contents.contains { if case .text(_, streaming: true) = $0 { true } else { false } } })
        let pid = try #require(probe.session.processID)

        #expect(probe.session.shutdown() == [pid])
        #expect(await eventually { probe.fake?.sawEndOfInput(in: probe.folder.url) == true })
        #expect(probe.received.last == .object(["type": "control_request", "request_id": "req_2", "request": .object(["subtype": "interrupt"])]))
        #expect(await eventually { probe.session.state == .ended })
        #expect(probe.session.problem == nil)
        #expect(!probe.session.send("more"))
    }

    @Test func shutdownWhileIdleOnlyClosesInput() async throws {
        let probe = try SessionProbe(FakeClaude(replaying: Fixture("01_plain_text")))
        probe.session.start()
        #expect(await eventually { probe.session.state == .running && probe.received.count == 1 })
        _ = probe.session.shutdown()
        #expect(await eventually { probe.fake?.sawEndOfInput(in: probe.folder.url) == true })
        #expect(probe.received.count == 1)
    }

    @Test func aLeftoverGroupIsEndedOnlyWhileItsOwnMembersLive() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.executable("claude", "#!/bin/sh\nsleep 30 &\nexit 3\n")
        let probe = SessionProbe(folder: folder, fake: nil, executable: script)
        probe.session.start()
        #expect(await eventually { probe.session.processID != nil })
        let group = try #require(probe.session.processID)
        defer { killpg(group, SIGKILL) }
        #expect(await eventually { probe.session.state == .ended })

        #expect(probe.session.shutdown() == [group])
        killpg(group, SIGKILL)
        #expect(await eventually { kill(-group, 0) == -1 })
        // The id may now belong to an unrelated group: it is never handed out again.
        #expect(probe.session.shutdown() == [])
    }

    @Test func theProcessReplacedAfterALoginFailureIsEndedToo() async throws {
        let fixture = try Fixture("20_error_not_logged_in")
        let folder = try TemporaryFolder()
        let lines = [3, 4, 5].compactMap { fixture.lines[$0 - 1].data }.map { $0 + Data("\n".utf8) }.reduce(Data(), +)
        try lines.write(to: folder.url.appendingPathComponent("login.json"))
        // Answers the first message with a failed login, then outlives its end of input.
        let first = try folder.executable("first", "#!/bin/sh\nread line\nread line\ncat \"$(dirname \"$0\")/login.json\"\nexec 0<&-\nwhile :; do sleep 0.1; done\n")
        let second = try folder.executable("second", "#!/bin/sh\ncat > /dev/null\n")
        let log = LaunchLog()
        let session = ChatSession(root: folder.url) { launch in
            log.sessions.append(launch)
            return ClaudeLaunch.prepare(folder: folder.url, session: launch, environment: ["PATH": "/usr/bin:/bin"],
                                        claudePath: (log.sessions.count == 1 ? first : second).path)
        }
        session.send("Reply with the word ok")
        #expect(await eventually { session.problem == .notLoggedIn })
        let old = try #require(session.processID)
        defer { killpg(old, SIGKILL) }

        session.send("again")
        #expect(await eventually { session.state == .running && session.processID != old })
        let new = try #require(session.processID)
        #expect(session.shutdown() == [new, old])
    }

    @Test func runningToolCallsFailWhenTheProcessEnds() async throws {
        let folder = try TemporaryFolder()
        let fixture = try Fixture("04_tool_permission_allowed")
        let output = [3, 14].compactMap { fixture.lines[$0 - 1].data }.map { $0 + Data("\n".utf8) }.reduce(Data(), +)
        try output.write(to: folder.url.appendingPathComponent("tool.json"))
        let script = try folder.executable("claude", "#!/bin/sh\nread line\ncat \"$(dirname \"$0\")/tool.json\"\nexit 3\n")
        let probe = SessionProbe(folder: folder, fake: nil, executable: script)
        probe.session.start()
        probe.session.send("hi")
        #expect(await eventually { probe.session.state == .ended })
        let calls = probe.contents.compactMap { if case .tools(let calls) = $0 { calls } else { nil } }.flatMap { $0 }
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { $0.status == .failed && $0.result == "Claude Code stopped before this finished." })
    }
}
