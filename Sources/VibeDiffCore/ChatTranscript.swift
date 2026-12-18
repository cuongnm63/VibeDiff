import Foundation

/// The conversation as chat items, built from Claude Code's messages; every mutation returns what changed.
public struct ChatTranscript: Sendable {
    /// Bytes kept of each tool input string, result and detail; the full text stays in Claude Code's own transcript.
    public static let payloadLimit = 16_384

    private static let readOnlyTools: Set<String> = ["Read", "Grep", "Glob", "LS"]
    private static let unreadableLimit = 65_536

    private struct StreamKey: Hashable { let messageID: String, index: Int }
    private struct Stream {
        let itemID: Int, isThinking: Bool
        var isSettled: Bool
    }

    public let root: URL
    public private(set) var items: [ChatItem] = []
    private var nextID = 0
    private var streams: [StreamKey: Stream] = [:]
    /// Tool use id to the id of the top-level item that holds the call, also for calls nested in a subagent.
    private var toolItems: [String: Int] = [:]
    private var deniedToolUses: Set<String> = []
    private var retryItem: Int?
    private var unreadableItem: Int?
    private var summaryFollows = false
    private var turnHasItems = false

    public init(root: URL) {
        self.root = root
    }

    public mutating func apply(_ message: IncomingMessage) -> [ChatChange] {
        let expectingSummary = summaryFollows
        summaryFollows = false
        switch message {
        case .stream(let update): return stream(update)
        case .assistant(let block): return assistant(block)
        case .toolResults(let results, _): return toolResults(results)
        case .userNote(.interrupted): return insert(.note(.interrupted, "Interrupted"))
        case .userNote(.commandOutput(let text)):
            return insert(.note(.commandOutput, text.trimmingCharacters(in: .whitespacesAndNewlines)))
        case .userNote(.plain(let text)): return insert(.note(expectingSummary ? .compacted : .info, text))
        case .permissionRequest(let request): return insert(.card(request, .open))
        case .cancelRequest(let requestID):
            guard let index = items.lastIndex(where: { $0.content.isOpenCard(requestID) }) else { return [] }
            items.remove(at: index)
            return [.removed(index)]
        case .turnFinished(let result): return finish(result)
        case .apiRetry(let attempt, let maxRetries):
            let text = "Retrying (\(attempt) of \(maxRetries))…"
            if let id = retryItem, let index = index(of: id), index == insertionIndex - 1 {
                items[index].content = .note(.retry, text)
                return [.updated(index)]
            }
            let changes = insert(.note(.retry, text))
            retryItem = nextID - 1
            return changes
        case .notice(.informational(let text)): return insert(.note(.info, text))
        case .notice(.permissionDenied(_, let text)): return insert(.note(.warning, text))
        case .notice(.taskStarted(let description)): return insert(.note(.task, "Agent started: \(description)"))
        case .notice(.taskFinished(let summary)): return insert(.note(.task, "Agent finished: \(summary)"))
        case .notice(.compacted):
            summaryFollows = true
            return insert(.divider("Conversation compacted"))
        case .conversationReset: return insert(.divider("New conversation"))
        case .unreadable(let text): return unreadable(text)
        case .sessionStarted, .status, .response, .thinkingTokens, .unknown: return []
        }
    }

    public mutating func addUser(_ text: String, queued: Bool) -> [ChatChange] {
        if queued { return insert(.user(text, queued: true), at: items.count, countsForTurn: false) }
        return insert(.user(text, queued: false))
    }

    public mutating func startNextQueued() -> [ChatChange] {
        let index = insertionIndex
        guard index < items.count, case .user(let text, queued: true) = items[index].content else { return [] }
        items[index].content = .user(text, queued: false)
        turnHasItems = true
        return [.updated(index)]
    }

    public mutating func answered(requestID: String, _ answer: PermissionAnswer, summary: String) -> [ChatChange] {
        guard let index = items.lastIndex(where: { $0.content.isOpenCard(requestID) }),
              case .card(let request, _) = items[index].content else { return [] }
        items[index].content = .card(request, .answered(summary))
        if case .deny = answer, let toolUseID = request.toolUseID { deniedToolUses.insert(toolUseID) }
        return [.updated(index)]
    }

    public mutating func add(_ content: ChatItemContent) -> [ChatChange] {
        insert(content)
    }

    public mutating func closeOpenCards() -> [ChatChange] {
        var changes: [ChatChange] = []
        for index in items.indices {
            guard case .card(let request, .open) = items[index].content else { continue }
            items[index].content = .card(request, .unanswered)
            changes.append(.updated(index))
        }
        return changes
    }

    /// No item stays streaming and no card stays open once the process is gone.
    public mutating func processEnded() -> [ChatChange] {
        settleStreams() + closeOpenCards()
    }

    public mutating func toggle(_ itemID: Int) -> [ChatChange] {
        for index in items.indices.reversed() where Self.toggle(itemID, in: &items[index]) {
            return [.updated(index)]
        }
        return []
    }

    // MARK: - Messages

    private mutating func stream(_ update: StreamUpdate) -> [ChatChange] {
        // A subagent's text is shown when its complete block arrives.
        guard update.parentToolUseID == nil else { return [] }
        switch update.event {
        case .text(let index, let piece): return append(piece, to: StreamKey(messageID: update.messageID, index: index), isThinking: false)
        case .thinking(let index, let piece): return append(piece, to: StreamKey(messageID: update.messageID, index: index), isThinking: true)
        case .blockStop(let index):
            let key = StreamKey(messageID: update.messageID, index: index)
            guard let stream = streams.removeValue(forKey: key), !stream.isSettled else { return [] }
            return settle(stream.itemID, text: nil)
        default: return []
        }
    }

    private mutating func append(_ piece: String, to key: StreamKey, isThinking: Bool) -> [ChatChange] {
        guard let stream = streams[key] else {
            let changes = insert(isThinking ? .thinking(piece, streaming: true) : .text(piece, streaming: true))
            streams[key] = Stream(itemID: nextID - 1, isThinking: isThinking, isSettled: false)
            return changes
        }
        guard !stream.isSettled, let index = index(of: stream.itemID) else { return [] }
        switch items[index].content {
        case .text(let text, _): items[index].content = .text(text + piece, streaming: true)
        case .thinking(let text, _): items[index].content = .thinking(text + piece, streaming: true)
        default: return []
        }
        return [.updated(index)]
    }

    /// Ends streaming of an item, with the complete text when given.
    private mutating func settle(_ itemID: Int, text final: String?) -> [ChatChange] {
        guard let index = index(of: itemID) else { return [] }
        switch items[index].content {
        case .text(let text, _): items[index].content = .text(final ?? text, streaming: false)
        case .thinking(let text, _): items[index].content = .thinking(final ?? text, streaming: false)
        default: return []
        }
        return [.updated(index)]
    }

    private mutating func assistant(_ block: AssistantBlock) -> [ChatChange] {
        if let parent = block.parentToolUseID { return nest(block, under: parent) }
        if block.isSynthetic || block.error != nil {
            guard case .text(let text) = block.block else { return [] }
            switch block.error {
            case "authentication_failed"?: return insert(.error(.notLoggedIn, text))
            case .some: return insert(.error(.api, text))
            case nil: return insert(.note(.commandOutput, text))
            }
        }
        switch block.block {
        case .text(let text): return settleOrInsert(block.messageID, text: text, isThinking: false)
        case .thinking(let text): return settleOrInsert(block.messageID, text: text, isThinking: true)
        case .toolUse(let id, let name, let input): return addTool(Self.call(id: id, name: name, input: input))
        case .other: return []
        }
    }

    /// One `assistant` line per content block: it replaces the streamed block of that message, or is new.
    private mutating func settleOrInsert(_ messageID: String, text: String, isThinking: Bool) -> [ChatChange] {
        let open = streams.filter { $0.key.messageID == messageID && !$0.value.isSettled && $0.value.isThinking == isThinking }
        guard let (key, stream) = open.min(by: { $0.key.index < $1.key.index }) else {
            return insert(isThinking ? .thinking(text, streaming: false) : .text(text, streaming: false))
        }
        streams[key]?.isSettled = true
        return settle(stream.itemID, text: text)
    }

    private mutating func addTool(_ call: ToolCall) -> [ChatChange] {
        let last = insertionIndex - 1
        if Self.readOnlyTools.contains(call.name), last >= 0, case .tools(var calls) = items[last].content,
           calls.allSatisfy({ $0.name == call.name }) {
            calls.append(call)
            items[last].content = .tools(calls)
            toolItems[call.id] = items[last].id
            return [.updated(last)]
        }
        let changes = insert(.tools([call]))
        toolItems[call.id] = nextID - 1
        return changes
    }

    private mutating func nest(_ block: AssistantBlock, under parent: String) -> [ChatChange] {
        guard let itemID = toolItems[parent], let index = index(of: itemID) else { return [] }
        let content: ChatItemContent
        switch block.block {
        case .text(let text): content = .text(text, streaming: false)
        case .thinking(let text): content = .thinking(text, streaming: false)
        case .toolUse(let id, let name, let input):
            content = .tools([Self.call(id: id, name: name, input: input)])
            toolItems[id] = itemID
        case .other: return []
        }
        let child = ChatItem(id: nextID, content: content, isExpanded: false)
        nextID += 1
        guard Self.updateCall(parent, in: &items[index], { $0.children.append(child) }) else { return [] }
        return [.updated(index)]
    }

    private mutating func toolResults(_ results: [ToolResult]) -> [ChatChange] {
        var changes: [ChatChange] = []
        for result in results {
            guard let itemID = toolItems[result.toolUseID], let index = index(of: itemID) else { continue }
            let status: ToolStatus = !result.isError ? .succeeded : deniedToolUses.contains(result.toolUseID) ? .denied : .failed
            let updated = Self.updateCall(result.toolUseID, in: &items[index]) { call in
                call.status = status
                call.result = Self.cap(result.text)
                call.details = result.details.map(Self.cap)
            }
            if updated, changes.last != .updated(index) { changes.append(.updated(index)) }
        }
        return changes
    }

    private mutating func settleStreams() -> [ChatChange] {
        var changes: [ChatChange] = []
        for stream in streams.values where !stream.isSettled {
            changes += settle(stream.itemID, text: nil)
        }
        streams = [:]
        return changes
    }

    private mutating func finish(_ result: TurnResult) -> [ChatChange] {
        var changes = settleStreams()
        retryItem = nil
        unreadableItem = nil
        guard turnHasItems else { return changes }
        let cost = result.totalCostUSD ?? 0
        changes += insert(.footer(durationMs: result.durationMs ?? 0, sessionCostUSD: cost > 0 ? cost : nil), countsForTurn: false)
        turnHasItems = false
        return changes
    }

    private mutating func unreadable(_ text: String) -> [ChatChange] {
        guard let id = unreadableItem, let index = index(of: id), case .note(.unreadable, let lines) = items[index].content else {
            let changes = insert(.note(.unreadable, text))
            unreadableItem = nextID - 1
            return changes
        }
        guard lines.utf8.count < Self.unreadableLimit else { return [] }
        items[index].content = .note(.unreadable, lines + "\n" + text)
        return [.updated(index)]
    }

    // MARK: - Items

    /// Before the queued bubbles, which stay last until their turn starts.
    private var insertionIndex: Int {
        var index = items.count
        while index > 0, case .user(_, queued: true) = items[index - 1].content { index -= 1 }
        return index
    }

    private mutating func insert(_ content: ChatItemContent, at position: Int? = nil, countsForTurn: Bool = true) -> [ChatChange] {
        let index = position ?? insertionIndex
        items.insert(ChatItem(id: nextID, content: content, isExpanded: false), at: index)
        nextID += 1
        if countsForTurn { turnHasItems = true }
        return [.inserted(index)]
    }

    private func index(of id: Int) -> Int? {
        items.lastIndex { $0.id == id }
    }

    private static func call(id: String, name: String, input: JSONValue) -> ToolCall {
        ToolCall(id: id, name: name, input: cap(input), status: .running, result: nil, details: nil, children: [])
    }

    private static func updateCall(_ id: String, in item: inout ChatItem, _ body: (inout ToolCall) -> Void) -> Bool {
        guard case .tools(var calls) = item.content else { return false }
        for index in calls.indices {
            if calls[index].id == id {
                body(&calls[index])
                item.content = .tools(calls)
                return true
            }
            for child in calls[index].children.indices where updateCall(id, in: &calls[index].children[child], body) {
                item.content = .tools(calls)
                return true
            }
        }
        return false
    }

    private static func toggle(_ id: Int, in item: inout ChatItem) -> Bool {
        if item.id == id {
            item.isExpanded.toggle()
            return true
        }
        guard case .tools(var calls) = item.content else { return false }
        for index in calls.indices {
            for child in calls[index].children.indices where toggle(id, in: &calls[index].children[child]) {
                item.content = .tools(calls)
                return true
            }
        }
        return false
    }

    // MARK: - Payload limit

    static func cap(_ text: String) -> String {
        let bytes = text.utf8
        guard bytes.count > payloadLimit else { return text }
        var end = bytes.index(bytes.startIndex, offsetBy: payloadLimit)
        while end > bytes.startIndex, UTF8.isContinuation(bytes[end]) { end = bytes.index(before: end) }
        let rest = bytes.count - bytes.distance(from: bytes.startIndex, to: end)
        return String(decoding: bytes[..<end], as: UTF8.self) + "\n… \(size(rest)) more not shown"
    }

    static func cap(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): .string(cap(text))
        case .array(let values): .array(values.map(cap))
        case .object(let members): .object(members.mapValues(cap))
        default: value
        }
    }

    private static func size(_ bytes: Int) -> String {
        if bytes >= 1 << 20 { return String(format: "%.1f MB", Double(bytes) / Double(1 << 20)) }
        if bytes >= 1 << 10 { return "\(bytes >> 10) KB" }
        return "\(bytes) bytes"
    }
}

private extension ChatItemContent {
    func isOpenCard(_ requestID: String) -> Bool {
        if case .card(let request, .open) = self { request.requestID == requestID } else { false }
    }
}
