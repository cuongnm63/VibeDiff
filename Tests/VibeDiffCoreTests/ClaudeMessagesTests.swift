import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite struct ClaudeMessagesTests {
    private func fixture(_ prefix: String) throws -> Fixture {
        let name = try #require(Fixture.names.first { $0.hasPrefix(prefix) })
        return try Fixture(name)
    }

    private func decode(_ text: String) -> IncomingMessage { IncomingMessage(line: Data(text.utf8)) }

    private func json(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }

    @Test func decodesEveryRecordedLine() throws {
        var count = 0
        for name in Fixture.names {
            for (number, message) in try Fixture(name).outputs {
                if case .unreadable = message { Issue.record("\(name) #\(number) is unreadable") }
                count += 1
            }
        }
        #expect(count > 300)
    }

    @Test func decodesPermissionRequest() throws {
        guard case .permissionRequest(let request) = try fixture("04").message(18) else {
            Issue.record("not a permission request"); return
        }
        #expect(request.toolName == "Write")
        #expect(request.input["file_path"]?.stringValue?.hasSuffix("/a.txt") == true)
        #expect(request.description == "a.txt")
        #expect(request.suggestions.count == 1)
        #expect(request.toolUseID != nil)
    }

    @Test func decodesSuggestionsAndBlockedPath() throws {
        guard case .permissionRequest(let request) = try fixture("05").message(15) else {
            Issue.record("not a permission request"); return
        }
        #expect(request.suggestions.count == 3)
        #expect(request.blockedPath == "/tmp/nothing-here")
    }

    @Test func decodesStreamEvents() throws {
        let fx = try fixture("02")
        let id = "msg_f6c03a446bf143b591ad"
        #expect(fx.message(6) == .stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .messageStart)))
        #expect(fx.message(7) == .stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .blockStart(index: 0, type: "thinking"))))
        #expect(fx.message(9) == .stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .thinking(index: 0, "The user wants ok."))))
        #expect(fx.message(14) == .stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .text(index: 1, "o"))))
        #expect(fx.message(15) == .stream(StreamUpdate(messageID: id, parentToolUseID: nil, event: .text(index: 1, "k"))))
        let tools = try fixture("04")
        guard case .stream(let update) = tools.message(12) else { Issue.record("not a stream event"); return }
        #expect(update.event == .inputJSON(index: 1, "{\"file_pat"))
        #expect(tools.message(10) == .stream(StreamUpdate(messageID: "msg_2948445cc93b41009282", parentToolUseID: nil, event: .blockStop(index: 0))))
    }

    @Test func decodesAssistantBlocks() throws {
        func block(_ prefix: String, _ number: Int) throws -> AssistantBlock {
            guard case .assistant(let block) = try fixture(prefix).message(number) else {
                throw Failure("\(prefix) #\(number) is not an assistant line")
            }
            return block
        }
        #expect(try block("02", 11).block == .thinking("The user wants ok."))
        #expect(try block("02", 16).block == .text("ok"))
        #expect(try block("02", 16).messageID == "msg_f6c03a446bf143b591ad")
        #expect(try block("11", 15).isAborted)
        #expect(try block("15", 11).isSynthetic)
        #expect(try block("02", 16).isSynthetic == false)
        let login = try block("20", 4)
        #expect(login.error == "authentication_failed")
        #expect(login.apiError == "no_credential")
        guard case .toolUse(let id, let name, let input) = try block("04", 14).block else {
            Issue.record("not a tool call"); return
        }
        #expect(id == "toolu_78d4b57280654df8af3b" && name == "Write")
        #expect(input["file_path"] == .string("a.txt"))
    }

    @Test func decodesToolResults() throws {
        guard case .toolResults(let results, let parent) = try fixture("04").message(20) else {
            Issue.record("not a tool result"); return
        }
        #expect(parent == nil)
        #expect(results.count == 1)
        #expect(results[0].toolUseID == "toolu_78d4b57280654df8af3b")
        #expect(results[0].isError == false)
        #expect(results[0].text.hasPrefix("File created successfully"))
        #expect(results[0].details?["type"] == .string("create"))
        guard case .toolResults(let blocks, _) = try fixture("17").message(7) else {
            Issue.record("not a tool result"); return
        }
        #expect(blocks[0].text.hasPrefix("Async agent launched successfully"))
        guard case .toolResults(let denied, _) = try fixture("05").message(17) else {
            Issue.record("not a tool result"); return
        }
        #expect(denied[0].isError)
        #expect(denied[0].text == "Denied by the spike host")
        #expect(denied[0].notExecuted)
        #expect(!results[0].notExecuted)
        guard case .toolResults(let rejected, _) = try fixture("12").message(23) else {
            Issue.record("not a tool result"); return
        }
        #expect(rejected[0].notExecuted)
    }

    @Test func decodesUserNotes() throws {
        #expect(try fixture("11").message(19) == .userNote(.interrupted))
        #expect(try fixture("12").message(25) == .userNote(.interrupted))
        #expect(try fixture("14").message(10) == .userNote(.commandOutput("Set model to `sonnet (claude-sonnet-5-5)`")))
        guard case .userNote(.plain(let summary)) = try fixture("15").message(44) else {
            Issue.record("not a plain note"); return
        }
        #expect(summary.hasPrefix("This session is being continued"))
    }

    @Test func skipsEchoedUserMessages() throws {
        #expect(try fixture("02").message(5) == .unknown("user/replay"))
    }

    @Test func decodesTurnResults() throws {
        guard case .turnFinished(let failed) = try fixture("19").message(7) else { Issue.record("no result"); return }
        #expect(failed.isError)
        #expect(failed.terminalReason == "api_error")
        guard case .turnFinished(let interrupted) = try fixture("11").message(20) else { Issue.record("no result"); return }
        #expect(interrupted.terminalReason == "aborted_streaming")
        guard case .turnFinished(let missing) = try fixture("18").message(27) else { Issue.record("no result"); return }
        #expect(missing.startupFailureReason == "resume_target_not_found")
        #expect(missing.errors.count == 1)
        guard case .turnFinished(let ok) = try fixture("01").message(6) else { Issue.record("no result"); return }
        #expect(ok.isError == false)
        #expect(ok.text == "ok")
        #expect(ok.durationMs != nil && ok.totalCostUSD != nil)
    }

    @Test func decodesControlLines() throws {
        #expect(try fixture("12").message(21) == .cancelRequest(requestID: "4c462a83-a0aa-4d08-993b-814dd3958a48"))
        let failure = ControlError(message: "Unsupported control request subtype: no_such_subtype")
        #expect(try fixture("14").message(13) == .response(requestID: "req_3", .failure(failure)))
        #expect(try fixture("14").message(7) == .response(requestID: "req_1", .success(.object(["mode": .string("acceptEdits")]))))
        #expect(try fixture("15").message(50) == .conversationReset(sessionID: "0c69f2ab-67af-44ea-a5f4-1cb400b9cf8d"))
        #expect(try fixture("19").message(4) == .apiRetry(attempt: 1, maxRetries: 2))
    }

    @Test func decodesSessionAndStatus() throws {
        guard case .sessionStarted(let info) = try fixture("01").message(4) else { Issue.record("no init"); return }
        #expect(info.sessionID == "0dfae4bf-d367-457c-aec7-50f62652a579")
        #expect(info.model == "claude-haiku-5-5")
        #expect(info.permissionMode == .ask)
        #expect(info.version == "2.1.352")
        #expect(try fixture("02").message(4) == .status(status: "requesting", permissionMode: nil))
        #expect(try fixture("14").message(9) == .status(status: nil, permissionMode: .acceptEdits))
        #expect(try fixture("02").message(8) == .thinkingTokens(5))
    }

    @Test func decodesNotices() throws {
        #expect(try fixture("15").message(43) == .notice(.compacted))
        guard case .notice(.permissionDenied(let tool, let message)) = try fixture("06").message(8) else {
            Issue.record("not a denial"); return
        }
        #expect(tool == "Write")
        #expect(message.contains("haven't granted"))
        guard case .notice(.informational(let text)) = try fixture("10").message(12) else {
            Issue.record("not informational"); return
        }
        #expect(text.hasPrefix("We're changing auto mode"))
        #expect(try fixture("17").message(6) == .notice(.taskStarted("Say ok")))
        #expect(try fixture("17").message(13) == .notice(.taskFinished("sub ok")))
    }

    @Test func decodesInitialize() throws {
        guard case .response(_, .success(let value)) = try fixture("03").message(3), let info = InitializeInfo(value) else {
            Issue.record("no initialize response"); return
        }
        #expect(info.commands.count == 49)
        #expect(info.commands[0].name == "compact")
        #expect(info.commands[0].argumentHint == "<optional custom summarization instructions>")
        #expect(info.commands.first { $0.name == "clear" }?.aliases == ["reset", "new"])
        #expect(info.models.count == 5)
        #expect(info.models.contains(ModelChoice(value: "sonnet", resolvedModel: "claude-sonnet-5-5", displayName: "Sonnet")))
        #expect(info.permissionMode == .ask)
        #expect(InitializeInfo(.string("nope")) == nil)
    }

    @Test func skipsWhatItDoesNotKnow() {
        #expect(decode(#"{"type":"brand_new"}"#) == .unknown("brand_new"))
        #expect(decode(#"{"type":"system","subtype":"x"}"#) == .unknown("system/x"))
        #expect(decode(#"{"type":"assistant"}"#) == .unknown("assistant"))
        #expect(decode(#"{"type":"system","subtype":"init"}"#) == .unknown("system/init"))
        #expect(decode(#"{"type":"control_request","request_id":"1","request":{"subtype":"later"}}"#) == .unknown("control_request/later"))
        #expect(decode("not json") == .unreadable("not json"))
        #expect(decode(#"[1,2]"#) == .unknown(""))
        #expect(decode(String(repeating: "x", count: 300)) == .unreadable(String(repeating: "x", count: 200)))
    }

    @Test func writesWholeLines() throws {
        let text = "a\nb \"c\" đường"
        let data = try OutgoingMessage.user(text).line()
        #expect(data.last == 0x0A)
        #expect(data.filter { $0 == 0x0A }.count == 1)
        let value = try json(data)
        #expect(value["type"] == .string("user"))
        #expect(value["message"]?["content"] == .string(text))
    }

    @Test func writesWhatTheRecordingsWrote() throws {
        func written(_ message: OutgoingMessage) throws -> JSONValue { try json(message.line()) }
        func recorded(_ prefix: String, _ number: Int) throws -> JSONValue { try fixture(prefix).json(number) }
        func answer(_ prefix: String, _ number: Int) throws -> (id: String, body: JSONValue) {
            let line = try recorded(prefix, number)
            return (try #require(line["response"]?["request_id"]?.stringValue), try #require(line["response"]?["response"]))
        }

        let allow = try answer("04", 19)
        let input = try #require(allow.body["updatedInput"])
        #expect(try written(.answer(requestID: allow.id, .allow(input: input))) == recorded("04", 19))

        let always = try answer("08", 7)
        let permissions = try #require(always.body["updatedPermissions"]?.arrayValue)
        #expect(try written(.answer(requestID: always.id, .allow(input: #require(always.body["updatedInput"]), permissions: permissions))) == recorded("08", 7))

        let deny = try answer("05", 16)
        #expect(try written(.answer(requestID: deny.id, .deny(message: "Denied by the spike host"))) == recorded("05", 16))

        let ask = try answer("09", 6)
        #expect(try written(.answer(requestID: ask.id, .allow(input: #require(ask.body["updatedInput"])))) == recorded("09", 6))

        #expect(try written(.request(id: "req_1", .initialize)) == recorded("03", 2))
        #expect(try written(.request(id: "req_1", .interrupt)) == recorded("11", 13))
        #expect(try written(.request(id: "req_1", .setPermissionMode(.acceptEdits))) == recorded("14", 6))
        #expect(try written(.request(id: "req_2", .setModel("sonnet"))) == recorded("14", 8))
        #expect(try written(.user("Reply with the word ok")) == recorded("01", 3))
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
