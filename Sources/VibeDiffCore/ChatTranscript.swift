import Foundation

/// The conversation as chat items, built from Claude Code's messages; every mutation returns what changed.
public struct ChatTranscript: Sendable {
    /// Bytes kept of each tool input string, result and detail; the full text stays in Claude Code's own transcript.
    public static let payloadLimit = 16_384

    /// Never part of a group: they have messages of their own, or a card.
    private static let aloneTools: Set<String> = ["Task", "Agent", "ExitPlanMode", "AskUserQuestion"]
    private static let unreadableLimit = 65_536

    private struct StreamKey: Hashable { let messageID: String, index: Int }
    private struct Stream {
        let itemID: Int, isThinking: Bool
        var isSettled: Bool
    }

    /// The folder claude runs in; tool paths are shown relative to it.
    public internal(set) var root: URL
    public private(set) var items: [ChatItem] = []
    private var nextID = 0
    private var streams: [StreamKey: Stream] = [:]
    /// Tool use id to the id of the top-level item that holds the call, also for calls nested in a subagent.
    private var toolItems: [String: Int] = [:]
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
        case .notice(.taskStarted(let description)): return insert(.note(.task, "Agent started: \(description)"))
        case .notice(.taskFinished(let summary)): return insert(.note(.task, "Agent finished: \(summary)"))
        case .notice(.compacted):
            summaryFollows = true
            return insert(.divider("Conversation compacted"))
        case .conversationReset: return insert(.divider("New conversation"))
        case .unreadable(let text): return unreadable(text)
        // The denied call's own result says the same.
        case .notice(.permissionDenied): return []
        case .sessionStarted, .status, .response, .thinkingTokens, .unknown: return []
        }
    }

    public mutating func addUser(_ text: String, queued: Bool, context: [ChatContext] = []) -> [ChatChange] {
        if queued { return insert(.user(text, queued: true), at: items.count, countsForTurn: false, context: context) }
        return insert(.user(text, queued: false), context: context)
    }

    public mutating func startNextQueued() -> [ChatChange] {
        let index = insertionIndex
        guard index < items.count, case .user(let text, queued: true) = items[index].content else { return [] }
        items[index].content = .user(text, queued: false)
        turnHasItems = true
        return [.updated(index)]
    }

    /// Messages whose turn never started in a process that ended, queued or not: marked as not sent, so later items go
    /// below them.
    public mutating func markNotSent(_ itemIDs: [Int]) -> [ChatChange] {
        var changes: [ChatChange] = []
        for id in itemIDs {
            guard let index = index(of: id), case .user(let text, _) = items[index].content else { continue }
            items[index].content = .notSent(text)
            changes.append(.updated(index))
        }
        return changes
    }

    /// Moves a message that was not sent to the end, queued again; returns its text and the id of its new bubble.
    public mutating func requeue(itemID: Int) -> (text: String, newID: Int, changes: [ChatChange])? {
        guard let index = index(of: itemID), case .notSent(let text) = items[index].content else { return nil }
        let context = items.remove(at: index).context
        let changes = [.removed(index)] + insert(.user(text, queued: true), at: items.count, countsForTurn: false, context: context)
        return (text, nextID - 1, changes)
    }

    public mutating func answered(requestID: String, _ answer: PermissionAnswer, summary: String) -> [ChatChange] {
        guard let index = items.lastIndex(where: { $0.content.isOpenCard(requestID) }),
              case .card(let request, _) = items[index].content else { return [] }
        items[index].content = .card(Self.closed(request), .answered(summary))
        return [.updated(index)]
    }

    public mutating func add(_ content: ChatItemContent) -> [ChatChange] {
        insert(content)
    }

    public mutating func closeOpenCards() -> [ChatChange] {
        var changes: [ChatChange] = []
        for index in items.indices {
            guard case .card(let request, .open) = items[index].content else { continue }
            items[index].content = .card(Self.closed(request), .unanswered)
            changes.append(.updated(index))
        }
        return changes
    }

    /// No item stays streaming, no call running and no card open once the process is gone.
    public mutating func processEnded() -> [ChatChange] {
        var changes = settleStreams()
        for index in items.indices where Self.failRunningCalls(in: &items[index]) && changes.last != .updated(index) {
            changes.append(.updated(index))
        }
        return changes + closeOpenCards()
    }

    /// Earlier messages go above everything shown, then the divider "Continued"; with nothing to show, one note says so.
    public mutating func load(_ history: [HistoryEntry]) -> [ChatChange] {
        var earlier = ChatTranscript(root: root)
        earlier.nextID = nextID
        for entry in history {
            switch entry {
            case .user(let text): _ = earlier.addUser(text, queued: false)
            case .message(let message): _ = earlier.apply(message)
            }
        }
        _ = earlier.settleStreams()
        for index in earlier.items.indices { _ = Self.failRunningCalls(in: &earlier.items[index]) }
        _ = earlier.add(earlier.items.isEmpty ? .note(.info, "Earlier messages could not be shown.") : .divider("Continued"))
        items.insert(contentsOf: earlier.items, at: 0)
        nextID = earlier.nextID
        return earlier.items.indices.map { .inserted($0) }
    }

    public mutating func toggle(_ itemID: Int) -> [ChatChange] {
        for index in items.indices.reversed() where Self.toggle(itemID, in: &items[index]) {
            return [.updated(index)]
        }
        return []
    }

    /// Shows or hides the input and result of one call in a group.
    public mutating func toggleCall(_ id: String) -> [ChatChange] {
        for index in items.indices.reversed() where Self.updateCall(id, in: &items[index], { $0.isExpanded.toggle() }) { return [.updated(index)] }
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
        guard !stream.isSettled, let index = index(of: stream.itemID), var text = takeText(at: index) else { return [] }
        text += piece
        items[index].content = stream.isThinking ? .thinking(text, streaming: true) : .text(text, streaming: true)
        return [.updated(index)]
    }

    /// Moves the text out of the item, so appending to it does not copy the whole block.
    private mutating func takeText(at index: Int) -> String? {
        let content = items[index].content
        switch content {
        case .text(let text, _), .thinking(let text, _):
            items[index].content = .divider("")
            return text
        default:
            return nil
        }
    }

    /// Ends streaming of an item, with the complete text when given.
    private mutating func settle(_ itemID: Int, text final: String?) -> [ChatChange] {
        guard let index = index(of: itemID) else { return [] }
        switch items[index].content {
        case .text(let text, _): items[index].content = .text(final ?? text, streaming: false)
        case .thinking(let text, _):
            guard !Self.isBlank(final ?? text) else {
                items.remove(at: index)
                return [.removed(index)]
            }
            items[index].content = .thinking(final ?? text, streaming: false)
        default: return []
        }
        return [.updated(index)]
    }

    /// Claude Code keeps most thoughts to itself: there is nothing to open.
    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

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
            if isThinking, Self.isBlank(text) { return [] }
            return insert(isThinking ? .thinking(text, streaming: false) : .text(text, streaming: false))
        }
        streams[key]?.isSettled = true
        return settle(stream.itemID, text: text)
    }

    private mutating func addTool(_ call: ToolCall) -> [ChatChange] {
        let last = insertionIndex - 1
        if last >= 0, Self.join(call, to: &items[last]) {
            toolItems[call.id] = items[last].id
            return [.updated(last)]
        }
        let changes = insert(.tools([call]))
        toolItems[call.id] = nextID - 1
        return changes
    }

    private static func join(_ call: ToolCall, to item: inout ChatItem) -> Bool {
        guard !aloneTools.contains(call.name), case .tools(var calls) = item.content, let first = calls.first, !aloneTools.contains(first.name) else { return false }
        // What was open stays open.
        if calls.count == 1 { calls[0].isExpanded = item.isExpanded }
        calls.append(call)
        item.content = .tools(calls)
        return true
    }

    private mutating func nest(_ block: AssistantBlock, under parent: String) -> [ChatChange] {
        guard let itemID = toolItems[parent], let index = index(of: itemID) else { return [] }
        let content: ChatItemContent
        switch block.block {
        case .text(let text): content = .text(text, streaming: false)
        case .thinking: return []
        case .toolUse(let id, let name, let input):
            let call = Self.call(id: id, name: name, input: input)
            toolItems[id] = itemID
            var joined = false
            _ = Self.updateCall(parent, in: &items[index]) { if let last = $0.children.indices.last { joined = Self.join(call, to: &$0.children[last]) } }
            if joined { return [.updated(index)] }
            content = .tools([call])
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
            let status: ToolStatus = !result.isError ? .succeeded : result.notExecuted ? .denied : .failed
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

    private mutating func insert(_ content: ChatItemContent, at position: Int? = nil, countsForTurn: Bool = true,
                                 context: [ChatContext] = []) -> [ChatChange] {
        let index = position ?? insertionIndex
        items.insert(ChatItem(id: nextID, content: content, isExpanded: false, context: context), at: index)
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

    private static func failRunningCalls(in item: inout ChatItem) -> Bool {
        guard case .tools(var calls) = item.content else { return false }
        var changed = false
        for index in calls.indices {
            if calls[index].status == .running {
                calls[index].status = .failed
                calls[index].result = calls[index].result ?? "Claude Code stopped before this finished."
                changed = true
            }
            for child in calls[index].children.indices where failRunningCalls(in: &calls[index].children[child]) { changed = true }
        }
        if changed { item.content = .tools(calls) }
        return changed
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
        cut(text, to: payloadLimit)
    }

    /// One budget for the whole value: strings past it are cut, and the rest of an array or object is left out.
    static func cap(_ value: JSONValue) -> JSONValue {
        var budget = payloadLimit
        return cap(value, budget: &budget)
    }

    // Costs follow the encoded size, quotes and separators included.
    private static func cap(_ value: JSONValue, budget: inout Int) -> JSONValue {
        switch value {
        case .string(let text):
            let size = text.utf8.count + 3
            if size <= budget {
                budget -= size
                return value
            }
            defer { budget = 0 }
            return .string(cut(text, to: max(budget - 3, 0)))
        case .array(let values):
            budget -= 2
            var kept: [JSONValue] = []
            for (index, element) in values.enumerated() {
                if budget <= 0 {
                    kept.append(.string("… \(values.count - index) more not shown"))
                    break
                }
                kept.append(cap(element, budget: &budget))
            }
            return .array(kept)
        case .object(let members):
            budget -= 2
            var kept: [String: JSONValue] = [:]
            // Small members first, so a path or a number is not crowded out by a long text beside it.
            let keys = members.keys.sorted { (weight(members[$0]!), $0) < (weight(members[$1]!), $1) }
            for (index, key) in keys.enumerated() {
                if budget <= 0 {
                    kept["…"] = .string("\(keys.count - index) more not shown")
                    break
                }
                budget -= key.utf8.count + 4
                kept[key] = cap(members[key]!, budget: &budget)
            }
            return .object(kept)
        default:
            budget -= 8
            return value
        }
    }

    private static func weight(_ value: JSONValue) -> Int {
        switch value {
        case .string(let text): text.utf8.count
        case .array, .object: .max
        default: 0
        }
    }

    private static func cut(_ text: String, to limit: Int) -> String {
        let bytes = text.utf8
        guard bytes.count > limit else { return text }
        var end = bytes.index(bytes.startIndex, offsetBy: limit)
        while end > bytes.startIndex, UTF8.isContinuation(bytes[end]) { end = bytes.index(before: end) }
        let rest = bytes.count - bytes.distance(from: bytes.startIndex, to: end)
        let kept = String(decoding: bytes[..<end], as: UTF8.self)
        return (kept.isEmpty ? "" : kept + "\n") + "… \(size(rest)) more not shown"
    }

    /// An answered or withdrawn card shows one line: its input keeps only what the title needs.
    private static func closed(_ request: PermissionRequest) -> PermissionRequest {
        PermissionRequest(
            requestID: request.requestID, toolName: request.toolName, displayName: request.displayName,
            input: ToolSummary.essentials(name: request.toolName, input: request.input), description: request.description,
            suggestions: [], blockedPath: request.blockedPath, toolUseID: request.toolUseID)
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
