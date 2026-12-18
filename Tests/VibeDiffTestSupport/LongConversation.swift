import Foundation

/// The design's long conversation: per turn a 300-character message, a 2,000-character markdown answer with a 40-line
/// TypeScript block, and 5 tool calls with 8 KB results. Invented content only.
public enum LongConversation {
    /// The project folder the fake's output names; a test replaces it with its own folder.
    public static let folder = "/Users/user/projects/long"
    public static let sessionID = "6c0f4e1a-2b3d-4e5f-8a9b-0c1d2e3f4a5b"
    /// Characters per streamed text delta.
    public static let deltaLength = 40

    public struct ToolCall {
        public let id: String
        public let name: String
        public let input: [String: Any]
        public let output: String
    }

    public static func message(_ turn: Int) -> String {
        fill("Turn \(turn): ", with: "Please check why the totals drift after a refund and keep the tests green. ", to: 300)
    }

    public static func answer(_ turn: Int) -> String {
        let code = ["export function total(items: Item[], rate: number): number {", "  let sum = 0;"]
            + (1...36).map { "  sum += items[\($0 % 7)].price * \($0);" }
            + ["  return Math.round(sum * rate);", "}"]
        let head = "## Turn \(turn): what changed\n\n"
        let tail = "\n\n```ts\n" + code.joined(separator: "\n") + "\n```\n\n- `src/module\(turn % 20).ts` keeps the offset\n- the tests pass\n"
        let prose = fill("", with: "The check in `compute` ignored the **offset**, so totals drifted after a refund. ",
                         to: 2_000 - head.count - tail.count)
        return head + prose + tail
    }

    public static func toolCalls(_ turn: Int) -> [ToolCall] {
        let file = "\(folder)/src/module\(turn % 20).ts"
        func output(_ line: (Int) -> String) -> String {
            var text = ""
            var number = 1
            while text.utf8.count < 8_192 {
                text += line(number) + "\n"
                number += 1
            }
            return String(text.utf8.prefix(8_192))!
        }
        return [
            ToolCall(id: "toolu_\(turn)_1", name: "Read", input: ["file_path": file],
                     output: output { "\($0)\tconst value\($0): number = compute(\($0), offset);" }),
            ToolCall(id: "toolu_\(turn)_2", name: "Grep", input: ["pattern": "compute\\(", "path": "\(folder)/src"],
                     output: output { "src/module\($0 % 20).ts:\($0): return compute(value, offset);" }),
            ToolCall(id: "toolu_\(turn)_3", name: "Edit", input: ["file_path": file, "old_string": "compute(value)", "new_string": "compute(value, offset)"],
                     output: output { "\($0)\t  sum += items[\($0 % 7)].price * rate;" }),
            ToolCall(id: "toolu_\(turn)_4", name: "Bash", input: ["command": "npm test", "description": "Run the unit tests"],
                     output: output { "  ok \($0) totals stay the same after refund \($0)" }),
            ToolCall(id: "toolu_\(turn)_5", name: "Bash", input: ["command": "npm run lint", "description": "Check the style"],
                     output: output { "src/module\($0 % 20).ts: \($0) files checked, no problems" }),
        ]
    }

    /// One step per turn, its lines 10 ms apart: the answer streamed in deltas, then the tool calls, then the result.
    public static func fakeClaude(turns: Int = 200) -> FakeClaude {
        FakeClaude(steps: (1...turns).map { FakeClaude.Step(output: lines(turn: $0), pause: 0.01) })
    }

    /// The same conversation as Claude Code's transcript file, recorded in `cwd`.
    public static func transcript(turns: Int = 200, cwd: URL) -> Data {
        var lines: [String] = []
        var parent: String?
        func entry(_ type: String, _ message: [String: Any], extra: [String: Any] = [:]) {
            let uuid = UUID().uuidString.lowercased()
            var value: [String: Any] = ["type": type, "uuid": uuid, "parentUuid": parent ?? NSNull(), "isSidechain": false,
                                        "cwd": cwd.path, "sessionId": sessionID, "message": message]
            value.merge(extra) { $1 }
            lines.append(json(value))
            parent = uuid
        }
        for turn in 1...turns {
            entry("user", ["role": "user", "content": message(turn)])
            entry("assistant", ["id": "msg_\(turn)", "role": "assistant", "content": [["type": "text", "text": answer(turn)]]])
            for call in toolCalls(turn) {
                entry("assistant", ["id": "msg_\(call.id)", "role": "assistant", "content": [relocated(toolUse(call), to: cwd.path)]])
                entry("user", ["role": "user", "content": [toolResult(call)]], extra: details(call).map { ["toolUseResult": $0] } ?? [:])
            }
            lines.append(json(["type": "last-prompt", "leafUuid": parent!, "sessionId": sessionID]))
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func lines(turn: Int) -> [String] {
        let messageID = "msg_\(turn)"
        func stream(_ event: [String: Any]) -> String {
            json(["type": "stream_event", "event": event, "session_id": sessionID, "parent_tool_use_id": NSNull(),
                  "uuid": UUID().uuidString.lowercased(), "api_message_id": messageID])
        }
        func assistant(_ id: String, _ block: [String: Any]) -> String {
            json(["type": "assistant", "message": ["id": id, "type": "message", "role": "assistant", "model": "claude-haiku-5-5",
                                                   "content": [block]],
                  "parent_tool_use_id": NSNull(), "session_id": sessionID, "uuid": UUID().uuidString.lowercased()])
        }
        let text = answer(turn)
        var output = [
            json(["type": "system", "subtype": "init", "cwd": folder, "session_id": sessionID, "model": "claude-haiku-5-5",
                  "permissionMode": "default", "claude_code_version": "2.1.352", "tools": ["Bash", "Edit", "Grep", "Read"]]),
            stream(["type": "message_start", "message": ["id": messageID, "type": "message", "role": "assistant", "content": []]]),
            stream(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
        ]
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: deltaLength, limitedBy: text.endIndex) ?? text.endIndex
            output.append(stream(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text[start..<end])]]))
            start = end
        }
        output += [
            assistant(messageID, ["type": "text", "text": text]),
            stream(["type": "content_block_stop", "index": 0]),
            stream(["type": "message_delta", "delta": ["stop_reason": "tool_use"]]),
            stream(["type": "message_stop"]),
        ]
        for call in toolCalls(turn) {
            output.append(assistant("msg_\(call.id)", toolUse(call)))
            var line: [String: Any] = ["type": "user", "message": ["role": "user", "content": [toolResult(call)]],
                                       "parent_tool_use_id": NSNull(), "session_id": sessionID, "uuid": UUID().uuidString.lowercased()]
            if let details = details(call) { line["tool_use_result"] = details }
            output.append(json(line))
        }
        output.append(json(["type": "result", "subtype": "success", "is_error": false, "duration_ms": 4_200, "num_turns": 6,
                            "result": text, "session_id": sessionID, "total_cost_usd": 0.0125 * Double(turn), "terminal_reason": "completed"]))
        return output
    }

    private static func toolUse(_ call: ToolCall) -> [String: Any] {
        ["type": "tool_use", "id": call.id, "name": call.name, "input": call.input]
    }

    private static func toolResult(_ call: ToolCall) -> [String: Any] {
        ["type": "tool_result", "tool_use_id": call.id, "content": call.output, "is_error": false]
    }

    private static func details(_ call: ToolCall) -> [String: Any]? {
        call.name == "Bash" ? ["stdout": call.output, "stderr": "", "interrupted": false] : nil
    }

    /// The tool input with `folder` replaced, for a transcript recorded elsewhere.
    private static func relocated(_ block: [String: Any], to path: String) -> [String: Any] {
        let text = json(block).replacingOccurrences(of: folder, with: path)
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? block
    }

    private static func fill(_ start: String, with sentence: String, to length: Int) -> String {
        var text = start
        while text.count < length { text += sentence }
        return String(text.prefix(length))
    }

    private static func json(_ value: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys]), as: UTF8.self)
    }
}
