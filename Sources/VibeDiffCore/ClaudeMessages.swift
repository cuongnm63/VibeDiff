import Foundation

// Typed form of the stream-json protocol; docs/claude-code-protocol.md says where each shape was recorded.

public struct PermissionMode: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let ask = PermissionMode(rawValue: "default")
    public static let acceptEdits = PermissionMode(rawValue: "acceptEdits")
    public static let plan = PermissionMode(rawValue: "plan")
    /// Claude Code's own checks decide, and stop what they find risky.
    public static let auto = PermissionMode(rawValue: "auto")
    /// The only modes the app sets; never one that allows everything, as bypassPermissions or dontAsk.
    public static let offered: [PermissionMode] = [.ask, .acceptEdits, .plan, .auto]

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - Written to claude

public enum ControlRequest: Equatable, Sendable {
    case initialize, interrupt, setPermissionMode(PermissionMode), setModel(String)
}

public enum PermissionAnswer: Equatable, Sendable {
    case allow(input: JSONValue, permissions: [JSONValue]? = nil)
    case deny(message: String)
}

public enum OutgoingMessage: Equatable, Sendable {
    case user(String, images: [ChatImage] = [])
    case request(id: String, ControlRequest)
    case answer(requestID: String, PermissionAnswer)

    public func line() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    private var value: JSONValue {
        switch self {
        case .user(let text, let images):
            let content: JSONValue = images.isEmpty ? .string(text)
                : .array(images.map(\.block) + (text.isEmpty ? [] : [.object(["type": .string("text"), "text": .string(text)])]))
            return .object(["type": .string("user"), "message": .object(["role": .string("user"), "content": content])])
        case .request(let id, let request):
            return .object(["type": .string("control_request"), "request_id": .string(id), "request": request.value])
        case .answer(let requestID, let answer):
            return .object([
                "type": .string("control_response"),
                "response": .object(["subtype": .string("success"), "request_id": .string(requestID), "response": answer.value]),
            ])
        }
    }
}

private extension ControlRequest {
    var value: JSONValue {
        switch self {
        case .initialize: .object(["subtype": .string("initialize")])
        case .interrupt: .object(["subtype": .string("interrupt")])
        case .setPermissionMode(let mode): .object(["subtype": .string("set_permission_mode"), "mode": .string(mode.rawValue)])
        case .setModel(let model): .object(["subtype": .string("set_model"), "model": .string(model)])
        }
    }
}

private extension PermissionAnswer {
    var value: JSONValue {
        switch self {
        case .allow(let input, let permissions):
            var body: [String: JSONValue] = ["behavior": .string("allow"), "updatedInput": input]
            if let permissions { body["updatedPermissions"] = .array(permissions) }
            return .object(body)
        case .deny(let message):
            return .object(["behavior": .string("deny"), "message": .string(message)])
        }
    }
}

/// One question of an `AskUserQuestion` call.
public struct AskedQuestion: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let label: String
        public let description: String
    }

    public let question: String
    public let header: String
    public let options: [Option]
    public let multiSelect: Bool
}

/// `AskUserQuestion` arrives as a permission request; the answer allows it with `answers` keyed by question text.
public enum QuestionAnswers {
    /// Empty when the input does not have the recorded shape.
    public static func questions(_ request: PermissionRequest) -> [AskedQuestion] {
        (request.input["questions"]?.arrayValue ?? []).compactMap { entry in
            guard let question = entry["question"]?.stringValue else { return nil }
            let options = (entry["options"]?.arrayValue ?? []).compactMap { option -> AskedQuestion.Option? in
                guard let label = option["label"]?.stringValue else { return nil }
                return AskedQuestion.Option(label: label, description: option["description"]?.stringValue ?? "")
            }
            return AskedQuestion(question: question, header: entry["header"]?.stringValue ?? "", options: options,
                                 multiSelect: entry["multiSelect"] == .bool(true))
        }
    }

    /// The questions go back unchanged; several choices are joined with ", ".
    public static func answer(_ request: PermissionRequest, choices: [String: [String]]) -> PermissionAnswer {
        var input: [String: JSONValue] = if case .object(let members) = request.input { members } else { [:] }
        var answers: [String: JSONValue] = [:]
        for (question, chosen) in choices where !chosen.isEmpty {
            answers[question] = .string(chosen.joined(separator: ", "))
        }
        input["answers"] = .object(answers)
        return .allow(input: .object(input))
    }
}

// MARK: - Read from claude

public enum ContentBlock: Equatable, Sendable {
    case text(String), thinking(String), toolUse(id: String, name: String, input: JSONValue), other(String)
}

public struct AssistantBlock: Equatable, Sendable {
    public let messageID: String
    public let block: ContentBlock
    public let parentToolUseID: String?
    public let isSynthetic: Bool
    public let isAborted: Bool
    public let error: String?
    public let apiError: String?
}

public enum StreamEvent: Equatable, Sendable {
    case messageStart, blockStart(index: Int, type: String), text(index: Int, String), thinking(index: Int, String)
    case inputJSON(index: Int, String), blockStop(index: Int), messageStop, other
}

public struct StreamUpdate: Equatable, Sendable {
    public let messageID: String
    public let parentToolUseID: String?
    public let event: StreamEvent
}

public struct ToolResult: Equatable, Sendable {
    public let toolUseID: String
    public let text: String
    public let isError: Bool
    public let details: JSONValue?
    /// The call never ran: denied, withdrawn by an interrupt, or refused without a permission host.
    public let notExecuted: Bool
}

public enum UserNote: Equatable, Sendable { case interrupted, commandOutput(String), plain(String) }

public struct PermissionRequest: Equatable, Sendable {
    public let requestID: String
    public let toolName: String
    public let displayName: String
    public let input: JSONValue
    public let description: String?
    public let suggestions: [JSONValue]
    public let blockedPath: String?
    public let toolUseID: String?
}

public struct SessionInfo: Equatable, Sendable {
    public let sessionID: String
    public let model: String
    public let permissionMode: PermissionMode
    public let version: String
    /// Also those that were added after the process began.
    public var commands: [String] = []

    public init(sessionID: String, model: String, permissionMode: PermissionMode, version: String, commands: [String] = []) {
        (self.sessionID, self.model, self.permissionMode, self.version, self.commands) = (sessionID, model, permissionMode, version, commands)
    }
}

public struct TurnResult: Equatable, Sendable {
    public let sessionID: String
    public let isError: Bool
    public let text: String?
    public let terminalReason: String?
    public let durationMs: Int?
    public let totalCostUSD: Double?
    public let errors: [String]
    public let startupFailureReason: String?
}

public enum Notice: Equatable, Sendable {
    case informational(String), permissionDenied(tool: String, message: String)
    case taskStarted(String), taskFinished(String), compacted
}

public struct ControlError: Error, Equatable, Sendable { public let message: String }

public enum IncomingMessage: Equatable, Sendable {
    case sessionStarted(SessionInfo)
    case status(status: String?, permissionMode: PermissionMode?)
    case stream(StreamUpdate)
    case assistant(AssistantBlock)
    case toolResults([ToolResult], parentToolUseID: String?)
    case userNote(UserNote)
    case permissionRequest(PermissionRequest)
    case cancelRequest(requestID: String)
    case response(requestID: String, Result<JSONValue, ControlError>)
    case turnFinished(TurnResult)
    case apiRetry(attempt: Int, maxRetries: Int)
    case thinkingTokens(Int)
    case notice(Notice)
    case conversationReset(sessionID: String)
    case unknown(String)
    case unreadable(String)

    /// Never throws: a line that cannot be understood becomes `.unknown` or `.unreadable`.
    public init(line: Data) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else {
            let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            self = .unreadable(String(text.prefix(200)))
            return
        }
        guard let type = value["type"]?.stringValue else {
            self = .unknown("")
            return
        }
        let subtype = value["subtype"]?.stringValue ?? value["request"]?["subtype"]?.stringValue
        let name = subtype.map { "\(type)/\($0)" } ?? type
        self = Self.decode(type: type, subtype: subtype, line: line) ?? .unknown(name)
    }

    private static func decode(type: String, subtype: String?, line: Data) -> IncomingMessage? {
        func shape<T: Decodable>(_ kind: T.Type) -> T? { try? JSONDecoder().decode(kind, from: line) }
        switch (type, subtype) {
        case ("system", "init"?):
            return shape(Wire.Init.self).map {
                .sessionStarted(SessionInfo(sessionID: $0.sessionID, model: $0.model, permissionMode: $0.permissionMode ?? .ask, version: $0.version ?? "", commands: $0.commands ?? []))
            }
        case ("system", "status"?):
            return shape(Wire.Status.self).map { .status(status: $0.status, permissionMode: $0.permissionMode) }
        case ("system", "thinking_tokens"?):
            return shape(Wire.ThinkingTokens.self).map { .thinkingTokens($0.tokens) }
        case ("system", "api_retry"?):
            return shape(Wire.ApiRetry.self).map { .apiRetry(attempt: $0.attempt, maxRetries: $0.maxRetries) }
        case ("system", "permission_denied"?):
            return shape(Wire.Denied.self).map { .notice(.permissionDenied(tool: $0.tool, message: $0.message)) }
        case ("system", "informational"?):
            return shape(Wire.Informational.self).map { .notice(.informational($0.content)) }
        case ("system", "compact_boundary"?):
            return .notice(.compacted)
        case ("system", "task_started"?):
            return shape(Wire.TaskStarted.self).map { .notice(.taskStarted($0.description)) }
        case ("system", "task_notification"?):
            return shape(Wire.TaskFinished.self).map { .notice(.taskFinished($0.summary ?? $0.status ?? "")) }
        case ("conversation_reset", _):
            return shape(Wire.Reset.self).map { .conversationReset(sessionID: $0.sessionID) }
        case ("stream_event", _):
            return shape(Wire.Stream.self).map { .stream($0.update) }
        case ("assistant", _):
            return shape(Wire.Assistant.self)?.message
        case ("user", _):
            return shape(Wire.User.self)?.message
        case ("control_request", _):
            return shape(Wire.Question.self)?.message
        case ("control_cancel_request", _):
            return shape(Wire.Cancel.self).map { .cancelRequest(requestID: $0.requestID) }
        case ("control_response", _):
            return shape(Wire.Answer.self)?.message
        case ("result", _):
            return shape(Wire.Result.self).map { .turnFinished($0.turn) }
        default:
            return nil
        }
    }
}

// MARK: - Answers to host requests

public struct SlashCommand: Equatable, Sendable {
    public let name: String
    public let description: String
    public let argumentHint: String
    public let aliases: [String]
    /// Set for a skill that only another account has: Claude Code does not know it here.
    public var account: String?

    public init(name: String, description: String = "", argumentHint: String = "", aliases: [String] = [], account: String? = nil) {
        (self.name, self.description, self.argumentHint, self.aliases, self.account) = (name, description, argumentHint, aliases, account)
    }
}

public struct ModelChoice: Equatable, Sendable {
    public let value: String
    public let resolvedModel: String
    public let displayName: String
}

public struct InitializeInfo: Equatable, Sendable {
    public let commands: [SlashCommand]
    public let models: [ModelChoice]
    public let permissionMode: PermissionMode?
    /// nil for a login without one, such as an API key.
    public let email: String?

    public init?(_ response: JSONValue) {
        guard let commands = response["commands"]?.arrayValue else { return nil }
        self.commands = commands.compactMap { entry in
            guard let name = entry["name"]?.stringValue else { return nil }
            return SlashCommand(
                name: name, description: entry["description"]?.stringValue ?? "",
                argumentHint: entry["argumentHint"]?.stringValue ?? "",
                aliases: entry["aliases"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        models = (response["models"]?.arrayValue ?? []).compactMap { entry in
            guard let value = entry["value"]?.stringValue else { return nil }
            return ModelChoice(
                value: value, resolvedModel: entry["resolvedModel"]?.stringValue ?? value,
                displayName: entry["displayName"]?.stringValue ?? value)
        }
        permissionMode = response["current_permission_mode"]?.stringValue.map(PermissionMode.init(rawValue:))
        email = response["account"]?["email"]?.stringValue
    }
}

// MARK: - Wire shapes

private enum Wire {
    struct Init: Decodable {
        let sessionID: String, model: String, permissionMode: PermissionMode?, version: String?, commands: [String]?
        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", model, permissionMode, version = "claude_code_version", commands = "slash_commands"
        }
    }

    struct Status: Decodable {
        let status: String?, permissionMode: PermissionMode?
    }

    struct ThinkingTokens: Decodable {
        let tokens: Int
        enum CodingKeys: String, CodingKey { case tokens = "estimated_tokens" }
    }

    struct ApiRetry: Decodable {
        let attempt: Int, maxRetries: Int
        enum CodingKeys: String, CodingKey { case attempt, maxRetries = "max_retries" }
    }

    struct Denied: Decodable {
        let tool: String, message: String
        enum CodingKeys: String, CodingKey { case tool = "tool_name", message }
    }

    struct Informational: Decodable { let content: String }

    struct TaskStarted: Decodable { let description: String }

    struct TaskFinished: Decodable { let summary: String?, status: String? }

    struct Reset: Decodable {
        let sessionID: String
        enum CodingKeys: String, CodingKey { case sessionID = "new_conversation_id" }
    }

    struct Cancel: Decodable {
        let requestID: String
        enum CodingKeys: String, CodingKey { case requestID = "request_id" }
    }

    struct Stream: Decodable {
        struct Event: Decodable {
            struct Block: Decodable { let type: String }
            struct Delta: Decodable { let type: String, text: String?, thinking: String?, partialJSON: String?
                enum CodingKeys: String, CodingKey { case type, text, thinking, partialJSON = "partial_json" }
            }
            let type: String, index: Int?, contentBlock: Block?, delta: Delta?
            enum CodingKeys: String, CodingKey { case type, index, contentBlock = "content_block", delta }
        }
        let event: Event, parent: String?, messageID: String
        enum CodingKeys: String, CodingKey { case event, parent = "parent_tool_use_id", messageID = "api_message_id" }

        var update: StreamUpdate {
            let index = event.index ?? 0
            let kind: StreamEvent
            switch event.type {
            case "message_start": kind = .messageStart
            case "message_stop": kind = .messageStop
            case "content_block_stop": kind = .blockStop(index: index)
            case "content_block_start": kind = event.contentBlock.map { .blockStart(index: index, type: $0.type) } ?? .other
            case "content_block_delta":
                if let text = event.delta?.text, event.delta?.type == "text_delta" {
                    kind = .text(index: index, text)
                } else if let thinking = event.delta?.thinking, event.delta?.type == "thinking_delta" {
                    kind = .thinking(index: index, thinking)
                } else if let json = event.delta?.partialJSON {
                    kind = .inputJSON(index: index, json)
                } else {
                    kind = .other
                }
            default: kind = .other
            }
            return StreamUpdate(messageID: messageID, parentToolUseID: parent, event: kind)
        }
    }

    struct Assistant: Decodable {
        struct Body: Decodable { let id: String, model: String?, content: [JSONValue] }
        let body: Body, parent: String?, aborted: Bool?, error: String?, apiError: String?
        enum CodingKeys: String, CodingKey { case body = "message", parent = "parent_tool_use_id", aborted, error, apiError = "api_error" }

        var message: IncomingMessage? {
            guard let first = body.content.first, let type = first["type"]?.stringValue else { return nil }
            let block: ContentBlock
            switch type {
            case "text": block = .text(first["text"]?.stringValue ?? "")
            case "thinking": block = .thinking(first["thinking"]?.stringValue ?? "")
            case "tool_use":
                guard let id = first["id"]?.stringValue, let name = first["name"]?.stringValue else { return nil }
                block = .toolUse(id: id, name: name, input: first["input"] ?? .object([:]))
            default: block = .other(type)
            }
            return .assistant(AssistantBlock(
                messageID: body.id, block: block, parentToolUseID: parent, isSynthetic: body.model == "<synthetic>",
                isAborted: aborted ?? false, error: error, apiError: apiError))
        }
    }

    struct User: Decodable {
        struct Body: Decodable { let content: JSONValue }
        let body: Body, parent: String?, isReplay: Bool?, details: JSONValue?, commandRun: JSONValue?, meta: JSONValue?
        enum CodingKeys: String, CodingKey {
            case body = "message", parent = "parent_tool_use_id", isReplay, details = "tool_use_result", commandRun = "local_command_run"
            case meta = "tool_result_meta"
        }

        var message: IncomingMessage? {
            if isReplay == true && commandRun == nil { return .unknown("user/replay") }
            let content = body.content
            if let text = content.stringValue { return .userNote(Self.note(text)) }
            guard let blocks = content.arrayValue else { return nil }
            let results = blocks.filter { $0["type"]?.stringValue == "tool_result" }
            if !results.isEmpty {
                let parsed = results.compactMap { block -> ToolResult? in
                    guard let id = block["tool_use_id"]?.stringValue else { return nil }
                    return ToolResult(
                        toolUseID: id, text: Self.text(of: block["content"]),
                        isError: block["is_error"] == .bool(true), details: results.count == 1 ? details : nil,
                        notExecuted: meta?.arrayValue?.contains { $0["id"]?.stringValue == id && $0["non_execution_kind"] != nil } ?? false)
                }
                return parsed.isEmpty ? nil : .toolResults(parsed, parentToolUseID: parent)
            }
            let texts = blocks.compactMap { $0["text"]?.stringValue }
            return texts.isEmpty ? nil : .userNote(Self.note(texts.joined(separator: "\n")))
        }

        private static func text(of content: JSONValue?) -> String {
            if let text = content?.stringValue { return text }
            return (content?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        }

        private static func note(_ text: String) -> UserNote {
            if text.hasPrefix("[Request interrupted") { return .interrupted }
            let open = "<local-command-stdout>", close = "</local-command-stdout>"
            if let start = text.range(of: open), let end = text.range(of: close, range: start.upperBound..<text.endIndex) {
                return .commandOutput(String(text[start.upperBound..<end.lowerBound]))
            }
            return .plain(text)
        }
    }

    struct Question: Decodable {
        let requestID: String, request: JSONValue
        enum CodingKeys: String, CodingKey { case requestID = "request_id", request }

        var message: IncomingMessage? {
            guard request["subtype"]?.stringValue == "can_use_tool",
                  let tool = request["tool_name"]?.stringValue, let input = request["input"] else { return nil }
            return .permissionRequest(PermissionRequest(
                requestID: requestID, toolName: tool, displayName: request["display_name"]?.stringValue ?? tool, input: input,
                description: request["description"]?.stringValue,
                suggestions: request["permission_suggestions"]?.arrayValue ?? [],
                blockedPath: request["blocked_path"]?.stringValue, toolUseID: request["tool_use_id"]?.stringValue))
        }
    }

    struct Answer: Decodable {
        struct Body: Decodable {
            let subtype: String, requestID: String, response: JSONValue?, error: String?
            enum CodingKeys: String, CodingKey { case subtype, requestID = "request_id", response, error }
        }
        let response: Body

        var message: IncomingMessage? {
            switch response.subtype {
            case "success": .response(requestID: response.requestID, .success(response.response ?? .null))
            case "error": .response(requestID: response.requestID, .failure(ControlError(message: response.error ?? "")))
            default: nil
            }
        }
    }

    struct Result: Decodable {
        let sessionID: String, isError: Bool, text: String?, terminalReason: String?, durationMs: Int?
        let totalCostUSD: Double?, errors: [String]?, startupFailureReason: String?
        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", isError = "is_error", text = "result", terminalReason = "terminal_reason"
            case durationMs = "duration_ms", totalCostUSD = "total_cost_usd", errors, startupFailureReason = "startup_failure_reason"
        }

        var turn: TurnResult {
            TurnResult(
                sessionID: sessionID, isError: isError, text: text, terminalReason: terminalReason, durationMs: durationMs,
                totalCostUSD: totalCostUSD, errors: errors ?? [], startupFailureReason: startupFailureReason)
        }
    }
}
