import Foundation
import os
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@MainActor
final class ConnectionProbe {
    let folder: TemporaryFolder
    let launch: ClaudeLaunch
    let connection: ClaudeConnection
    var messages: [IncomingMessage] = []
    var ending: (ClaudeConnection.Ending, String)?

    convenience init(_ fake: FakeClaude, onRead: (@Sendable (IncomingMessage) -> Void)? = nil) throws {
        let folder = try TemporaryFolder()
        let claude = try fake.install(in: folder.url)
        try self.init(folder: folder, executable: claude.path, onRead: onRead)
    }

    init(folder: TemporaryFolder, executable: String, onRead: (@Sendable (IncomingMessage) -> Void)? = nil) throws {
        self.folder = folder
        launch = try ClaudeLaunch.prepare(folder: folder.url, session: .new(id: "u"), environment: ["PATH": "/usr/bin:/bin"],
                                          claudePath: executable).get()
        connection = ClaudeConnection(launch)
        connection.onMessage = { [unowned self] in messages.append($0) }
        connection.onEnd = { [unowned self] in ending = ($0, $1) }
        connection.onRead.set(onRead)
        try connection.start()
    }

    func waitForEnd() async -> Bool {
        connection.closeInput()
        return await eventually { self.ending != nil }
    }
}

@MainActor
struct ClaudeConnectionTests {
    private static func line(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static let validLine = #"{"type":"system","subtype":"status","status":"requesting"}"#

    @Test func deliversMessagesInOrder() async throws {
        let fixture = try Fixture("01_plain_text")
        let fake = try FakeClaude(replaying: fixture)
        let probe = try ConnectionProbe(fake)
        probe.connection.send(.user("Reply with the word ok"))
        probe.connection.send(.user("Reply with the word ok again"))

        let expected = [4, 5, 6, 8, 9, 10].map(fixture.message)
        #expect(await eventually { probe.messages.count >= expected.count })
        #expect(probe.messages == expected)
        guard case .sessionStarted = probe.messages.first, case .turnFinished = probe.messages.last else {
            Issue.record("unexpected kinds: \(probe.messages)")
            return
        }
        #expect(await probe.waitForEnd())
        #expect(probe.ending?.0 == .exited(0))
        #expect(try fake.arguments(in: probe.folder.url) == probe.launch.arguments)
        #expect(fake.sawEndOfInput(in: probe.folder.url))
    }

    @Test func theReadHookHearsEachLineOffTheMainThread() async throws {
        let line = #"{"type":"system","subtype":"status","status":"read-hook-check"}"#
        let heard = OSAllocatedUnfairLock(initialState: [Bool]())
        let probe = try ConnectionProbe(FakeClaude(start: .init(output: [line, line]), steps: [])) { message in
            if case .status(let status, _) = message, status == "read-hook-check" { heard.withLock { $0.append(Thread.isMainThread) } }
        }
        #expect(await eventually { probe.messages.count == 2 })
        #expect(heard.withLock { $0 } == [false, false])
        #expect(await probe.waitForEnd())
    }

    @Test func numbersRequests() async throws {
        let fake = FakeClaude(steps: [])
        let probe = try ConnectionProbe(fake)
        #expect(probe.connection.request(.initialize) == "req_1")
        #expect(probe.connection.request(.interrupt) == "req_2")

        #expect(await eventually { (try? fake.received(in: probe.folder.url).count) == 2 })
        #expect(try fake.received(in: probe.folder.url) == [
            .object(["type": .string("control_request"), "request_id": .string("req_1"), "request": .object(["subtype": .string("initialize")])]),
            .object(["type": .string("control_request"), "request_id": .string("req_2"), "request": .object(["subtype": .string("interrupt")])]),
        ])
        #expect(await eventually {
            probe.messages.contains { if case .response(requestID: "req_1", .success) = $0 { true } else { false } }
        })
        #expect(await probe.waitForEnd())
    }

    @Test func readsAFiveMegabyteLine() async throws {
        let text = String(repeating: "abcdefghij", count: 500_000)
        let result = try Self.line(.object([
            "type": .string("user"),
            "message": .object(["role": .string("user"), "content": .array([.object([
                "type": .string("tool_result"), "tool_use_id": .string("toolu_1"), "content": .string(text),
            ])])]),
        ]))
        let probe = try ConnectionProbe(FakeClaude(start: .init(output: [result, Self.validLine]), steps: []))

        #expect(await eventually { probe.messages.count >= 2 })
        guard case .toolResults(let results, _) = probe.messages.first else {
            Issue.record("first message: \(String(describing: probe.messages.first).prefix(200))")
            return
        }
        #expect(results.first?.text.count == 5_000_000)
        #expect(probe.messages[1] == .status(status: "requesting", permissionMode: nil))
        #expect(await probe.waitForEnd())
    }

    @Test func dropsALineOverTheLimit() async throws {
        let long = String(repeating: "x", count: 5_000)
        let folder = try TemporaryFolder()
        let claude = try FakeClaude(start: .init(output: [long, Self.validLine]), steps: []).install(in: folder.url)
        let launch = try ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: [:], claudePath: claude.path).get()
        let connection = ClaudeConnection(launch)
        connection.lineLimit = 1_000
        var messages: [IncomingMessage] = []
        connection.onMessage = { messages.append($0) }
        try connection.start()

        #expect(await eventually { messages.count >= 2 })
        #expect(messages == [.unreadable(String(long.prefix(200))), .status(status: "requesting", permissionMode: nil)])
        connection.closeInput()
    }

    @Test func answersInitializeWithItsOwnID() async throws {
        let fixture = try Fixture("03_initialize_control_request")
        let probe = try ConnectionProbe(FakeClaude(replaying: fixture))
        #expect(probe.connection.request(.interrupt) == "req_1")
        #expect(probe.connection.request(.initialize) == "req_2")

        #expect(await eventually { probe.messages.contains { if case .response = $0 { true } else { false } } })
        guard case .response(requestID: let id, .success(let body)) = probe.messages.first(where: {
            if case .response = $0 { true } else { false }
        }), case .response(_, .success(let recorded)) = fixture.message(3) else {
            Issue.record("no answer: \(probe.messages)")
            return
        }
        #expect(id == "req_2")
        #expect(body == recorded)
        #expect(await probe.waitForEnd())
    }

    @Test func reportsUnreadableOutput() async throws {
        let probe = try ConnectionProbe(FakeClaude(start: .init(output: ["hello", Self.validLine]), steps: []))
        #expect(await eventually { probe.messages.count >= 2 })
        #expect(probe.messages == [.unreadable("hello"), .status(status: "requesting", permissionMode: nil)])
        #expect(await probe.waitForEnd())
    }

    @Test func reportsExitAndErrors() async throws {
        let probe = try ConnectionProbe(FakeClaude(start: .init(errors: ["boom"]), steps: [], exitCode: 7))
        #expect(await probe.waitForEnd())
        #expect(probe.ending?.0 == .exited(7))
        #expect(probe.ending?.1 == "boom")
        #expect(probe.connection.pid == nil)
    }

    @Test func keepsTheLastTwentyErrorLines() async throws {
        let errors = (1...30).map { "line \($0)" }
        let probe = try ConnectionProbe(FakeClaude(start: .init(errors: errors), steps: []))
        #expect(await probe.waitForEnd())
        #expect(probe.ending?.1 == errors.suffix(20).joined(separator: "\n"))
    }

    @Test func reportsASignal() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.executable("claude", "#!/bin/sh\nkill -TERM $$\n")
        let probe = try ConnectionProbe(folder: folder, executable: script.path)
        #expect(await probe.waitForEnd())
        #expect(probe.ending?.0 == .signalled(SIGTERM))
    }

    @Test func runsInItsOwnProcessGroup() async throws {
        let probe = try ConnectionProbe(FakeClaude(steps: []))
        let pid = try #require(probe.connection.pid)
        #expect(getpgid(pid) == pid)
        #expect(probe.connection.processGroup == pid)
        #expect(await probe.waitForEnd())
        #expect(probe.connection.pid == nil)
        #expect(probe.connection.processGroup == pid)
    }

    @Test func endsWhileABackgroundChildHoldsTheOutput() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.executable("claude", "#!/bin/sh\necho '\(Self.validLine)'\nsleep 30 &\nexit 3\n")
        let probe = try ConnectionProbe(folder: folder, executable: script.path)
        let group = try #require(probe.connection.processGroup)
        defer { killpg(group, SIGKILL) }

        #expect(await eventually(timeout: .seconds(3)) { probe.ending != nil })
        #expect(probe.ending?.0 == .exited(3))
        #expect(probe.messages == [.status(status: "requesting", permissionMode: nil)])
    }

    @Test func droppingTheConnectionEndsInput() async throws {
        let fake = FakeClaude(steps: [])
        let folder = try TemporaryFolder()
        let claude = try fake.install(in: folder.url)
        let launch = try ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: [:], claudePath: claude.path).get()
        var connection: ClaudeConnection? = ClaudeConnection(launch)
        try connection?.start()
        weak let dropped = connection
        connection = nil
        #expect(dropped == nil)
        #expect(await eventually { fake.sawEndOfInput(in: folder.url) })
    }

    @Test func inheritsNoOtherDescriptors() async throws {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        // Moved high so they cannot be mistaken for the listing's own descriptors.
        let inherited = [fcntl(ends[0], F_DUPFD, 200), fcntl(ends[1], F_DUPFD, 200)]
        close(ends[0])
        close(ends[1])
        defer { inherited.forEach { close($0) } }
        #expect(inherited.allSatisfy { $0 >= 200 && fcntl($0, F_GETFD) & FD_CLOEXEC == 0 })

        let probe = try ConnectionProbe(FakeClaude(steps: []))
        #expect(await probe.waitForEnd())
        let listing = try String(contentsOf: probe.folder.url.appendingPathComponent("fds"), encoding: .utf8)
        let open = Set(listing.split(separator: "\n").compactMap { Int32($0) })
        #expect(open.isSuperset(of: [0, 1, 2]))
        #expect(open.isDisjoint(with: inherited))
    }

    @Test func writingAfterExitDoesNotCrash() async throws {
        let folder = try TemporaryFolder()
        let probe = try ConnectionProbe(folder: folder, executable: "/usr/bin/true")
        let pid = try #require(probe.connection.pid)
        // Waiting without leaving the main actor keeps the ending from closing stdin, so both writes meet a pipe without a reader.
        let deadline = ContinuousClock.now + .seconds(5)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline { usleep(10_000) }
        #expect(kill(pid, 0) != 0)
        probe.connection.send(.user("x"))
        probe.connection.send(.user("x"))
        #expect(await eventually { probe.ending != nil })
        #expect(probe.ending?.0 == .exited(0))
        probe.connection.send(.user("x"))
    }

    @Test func startFailsWithTheSystemReason() throws {
        let folder = try TemporaryFolder()
        let script = try folder.executable("claude", "#!/no/such/interpreter\n")
        let launch = try ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: [:], claudePath: script.path).get()
        let connection = ClaudeConnection(launch)
        #expect(throws: POSIXError.self) { try connection.start() }
        #expect(connection.pid == nil)
    }
}
