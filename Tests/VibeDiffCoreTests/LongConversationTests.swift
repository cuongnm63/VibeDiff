import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

/// The design's long conversation, as the measurements in ChatChecks use it.
struct LongConversationTests {
    @Test func turnsHaveTheDesignedSizes() throws {
        for turn in [1, 9, 200] {
            #expect(LongConversation.message(turn).count == 300)
            let answer = LongConversation.answer(turn)
            #expect(answer.count == 2_000)
            let code = try #require(answer.firstRange(of: "```ts\n")).upperBound
            let end = try #require(answer[code...].firstRange(of: "\n```")).lowerBound
            #expect(answer[code..<end].split(separator: "\n", omittingEmptySubsequences: false).count == 40)
            let calls = LongConversation.toolCalls(turn)
            #expect(calls.count == 5)
            #expect(calls.allSatisfy { $0.output.utf8.count == 8_192 })
        }
    }

    @Test func theFakeStreamsEachAnswerInReadableLines() throws {
        let folder = try TemporaryFolder()
        _ = try LongConversation.fakeClaude(turns: 2).install(in: folder.url)
        for step in 1...2 {
            let text = try String(contentsOf: folder.url.appendingPathComponent("\(step).out"), encoding: .utf8)
            let messages = text.split(separator: "\n").map { IncomingMessage(line: Data($0.utf8)) }
            var streamed = ""
            var tools = 0, results = 0, finished = 0, skipped = 0
            for message in messages {
                switch message {
                case .stream(let update): if case .text(_, let piece) = update.event { streamed += piece }
                case .assistant(let block): if case .toolUse = block.block { tools += 1 }
                case .toolResults(let parsed, _): results += parsed.count
                case .turnFinished(let result): finished += result.isError ? 0 : 1
                case .sessionStarted: break
                case .unknown: skipped += 1
                case .unreadable(let line): Issue.record("unreadable line \(line)")
                default: break
                }
            }
            #expect(streamed == LongConversation.answer(step))
            #expect(tools == 5 && results == 5 && finished == 1)
            // message_delta, which the app skips, as in the recordings.
            #expect(skipped == 1)
            #expect(try String(contentsOf: folder.url.appendingPathComponent("\(step).pause"), encoding: .utf8) == "0.01\n")
        }
    }

    @Test func theTranscriptHoldsTheSameConversation() throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appendingPathComponent("long.jsonl")
        try LongConversation.transcript(turns: 3, cwd: folder.url).write(to: file)
        let entries = try TranscriptHistory.entries(in: file)
        let users = entries.compactMap { if case .user(let text) = $0 { text } else { nil } }
        #expect(users == (1...3).map(LongConversation.message))
        let answers = entries.compactMap { entry -> String? in
            if case .message(.assistant(let block)) = entry, case .text(let text) = block.block { return text }
            return nil
        }
        #expect(answers == (1...3).map(LongConversation.answer))
        let results = entries.filter { if case .message(.toolResults) = $0 { true } else { false } }
        #expect(results.count == 15)
    }
}
