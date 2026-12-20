import Foundation

public enum ToolStatus: Equatable, Sendable { case running, succeeded, failed, denied }

public struct ToolCall: Equatable, Sendable {
    public let id: String, name: String, input: JSONValue
    public var status: ToolStatus, result: String?, details: JSONValue?
    /// Lines with this call's id as `parent_tool_use_id`: a subagent's own messages.
    public var children: [ChatItem]
    /// Within a group, whether its input and result are shown.
    public var isExpanded = false
}

public enum CardState: Equatable, Sendable { case open, answered(String), unanswered }
public enum NoteKind: Equatable, Sendable { case interrupted, commandOutput, retry, compacted, task, warning, unreadable, info }
public enum ErrorKind: Equatable, Sendable { case api, notLoggedIn }

public enum ChatItemContent: Equatable, Sendable {
    case user(String, queued: Bool)
    /// A queued message whose process ended before its turn; a restart queues it again.
    case notSent(String)
    /// Markdown.
    case text(String, streaming: Bool)
    case thinking(String, streaming: Bool)
    /// One line; several calls that came right after each other are a group.
    case tools([ToolCall])
    /// A permission question, AskUserQuestion or ExitPlanMode.
    case card(PermissionRequest, CardState)
    case note(NoteKind, String)
    case error(ErrorKind, String)
    case divider(String)
    case footer(durationMs: Int, sessionCostUSD: Double?)
}

public struct ChatItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public var content: ChatItemContent
    public var isExpanded: Bool
    /// What went along with the user's message.
    public var context: [ChatContext] = []
}

/// Item indexes, in the order the changes were applied.
public enum ChatChange: Equatable, Sendable { case inserted(Int), updated(Int), removed(Int) }

/// The one-line title of a tool call.
public struct ToolSummary: Equatable, Sendable {
    public let title: String
    /// Relative to the root; only for tools that change a file inside the repository.
    public let filePath: String?

    private static let fileTools: Set<String> = ["Write", "Edit", "MultiEdit", "NotebookEdit"]

    public static func make(name: String, input: JSONValue, root: URL) -> ToolSummary {
        func text(_ key: String) -> String { input[key]?.stringValue ?? "" }
        switch name {
        case "Bash":
            let line = text("command").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return ToolSummary(title: "Bash: " + cut(line), filePath: nil)
        case "Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "LS":
            let raw = name == "NotebookEdit" ? text("notebook_path") : name == "LS" ? text("path") : text("file_path")
            let inside = RepositoryPath.relative(raw, root: root)
            let verb = name == "LS" ? "List" : name
            return ToolSummary(title: "\(verb) \(inside ?? raw)", filePath: fileTools.contains(name) ? inside : nil)
        case "Grep": return ToolSummary(title: "Search \"\(text("pattern"))\"", filePath: nil)
        case "Glob": return ToolSummary(title: "Find \"\(text("pattern"))\"", filePath: nil)
        case "WebFetch": return ToolSummary(title: "Fetch " + (URL(string: text("url"))?.host() ?? text("url")), filePath: nil)
        case "WebSearch": return ToolSummary(title: "Search the web: " + text("query"), filePath: nil)
        case "Task", "Agent": return ToolSummary(title: "Agent: " + text("description"), filePath: nil)
        case "ExitPlanMode": return ToolSummary(title: "Plan", filePath: nil)
        case "AskUserQuestion":
            let questions = (input["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
            guard let first = questions.first.map({ cut(firstLine($0)) }) else { return ToolSummary(title: name, filePath: nil) }
            return ToolSummary(title: questions.count == 1 ? "Question: \(first)" : "\(questions.count) questions: \(first) …", filePath: nil)
        default:
            guard case .object(let members) = input,
                  let first = members.keys.sorted().lazy.compactMap({ members[$0]?.stringValue }).first(where: { !$0.isEmpty })
            else { return ToolSummary(title: name, filePath: nil) }
            let line = first.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? first
            return ToolSummary(title: "\(name): \(cut(line))", filePath: nil)
        }
    }

    /// Only the members `make` reads, each cut to its first line, so the title stays the same.
    static func essentials(name: String, input: JSONValue) -> JSONValue {
        let keys: [String]
        switch name {
        case "Bash": keys = ["command"]
        case "Read", "Write", "Edit", "MultiEdit": keys = ["file_path"]
        case "NotebookEdit": keys = ["notebook_path"]
        case "LS": keys = ["path"]
        case "Grep", "Glob": keys = ["pattern"]
        case "WebFetch": keys = ["url"]
        case "WebSearch": keys = ["query"]
        case "Task", "Agent": keys = ["description"]
        case "ExitPlanMode": keys = []
        case "AskUserQuestion":
            let questions = (input["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
            return .object(["questions": .array(questions.map { .object(["question": .string(String(firstLine($0).prefix(1_024)))]) })])
        default:
            guard case .object(let members) = input else { return .object([:]) }
            keys = members.keys.sorted().first { members[$0]?.stringValue?.isEmpty == false }.map { [$0] } ?? []
        }
        var kept: [String: JSONValue] = [:]
        for key in keys {
            guard let text = input[key]?.stringValue else { continue }
            let line = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            kept[key] = .string(String(line.prefix(1_024)))
        }
        return .object(kept)
    }

    private static func firstLine(_ text: String) -> String {
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    private static func cut(_ line: String) -> String {
        line.count > 80 ? String(line.prefix(80)) + "…" : line
    }

    /// For a line of the chat: a command as Claude described it, else without the folder it starts in.
    public static func line(_ call: ToolCall, root: URL) -> ToolSummary {
        if call.name.hasPrefix("mcp__") {
            // `mcp__claude_ai_Linear__save_issue`
            let parts = call.name.dropFirst(5).split(separator: "__", maxSplits: 1).map(String.init)
            func words(_ text: String) -> String { text.split { "_-".contains($0) }.joined(separator: " ") }
            let server = words(parts.first?.replacing(/^claude_ai_|^plugin_/, with: "") ?? ""), tool = parts.count > 1 ? words(parts[1]) : ""
            if !server.isEmpty, !tool.isEmpty { return ToolSummary(title: "\(server.prefix(1).uppercased() + server.dropFirst()): \(tool)", filePath: nil) }
        }
        guard call.name == "Bash" else { return make(name: call.name, input: call.input, root: root) }
        let description = cut(firstLine(call.input["description"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces))
        if !description.isEmpty { return ToolSummary(title: description, filePath: nil) }
        let command = call.input["command"]?.stringValue ?? "", rest = command.replacing(/^\s*cd\s+(?:"[^"]*"|\S+)\s*(?:&&|;|\n)\s*/, with: "", maxReplacements: 1)
        return make(name: "Bash", input: .object(["command": .string(rest.isEmpty ? command : rest)]), root: root)
    }

    private enum Kind: Hashable { case command, edit, read, search, list, fetch, other }

    /// "Ran 3 commands, edited 2 files", in the order they came first.
    public static func group(_ calls: [ToolCall], root: URL) -> String {
        guard let first = calls.first else { return "" }
        guard calls.count > 1 else { return line(first, root: root).title }
        var order: [Kind] = [], members: [Kind: [ToolCall]] = [:]
        for call in calls {
            let kind: Kind = switch call.name {
            case "Bash": .command
            case "Edit", "MultiEdit", "Write", "NotebookEdit": .edit
            case "Read": .read
            case "Grep", "Glob", "WebSearch": .search
            case "LS": .list
            case "WebFetch": .fetch
            default: .other
            }
            if members[kind] == nil { order.append(kind) }
            members[kind, default: []].append(call)
        }
        let isRunning = calls.contains { $0.status == .running }
        let parts = order.map { kind -> String in
            let calls = members[kind] ?? []
            // A file that was changed five times is one file.
            func files(_ key: String) -> Int { Set(calls.map { ($0.input[key] ?? $0.input["notebook_path"])?.stringValue ?? $0.id }).count }
            let (verbs, count, noun): ((String, String), Int, String) = switch kind {
            case .command: (("ran", "running"), calls.count, "command")
            case .edit: (("edited", "editing"), files("file_path"), "file")
            case .read: (("read", "reading"), files("file_path"), "file")
            case .search: (("searched", "searching"), calls.count, "time")
            case .list: (("listed", "listing"), files("path"), "folder")
            case .fetch: (("fetched", "fetching"), calls.count, "page")
            case .other: (("used", "using"), calls.count, "tool")
            }
            return "\(isRunning ? verbs.1 : verbs.0) \(count) \(noun)\(count == 1 ? "" : "s")"
        }.joined(separator: ", ")
        return parts.prefix(1).uppercased() + parts.dropFirst()
    }
}

enum RepositoryPath {
    /// `path` relative to `root` when it lies inside it, after resolving symbolic links; nil otherwise.
    static func relative(_ path: String, root: URL) -> String? {
        guard !path.isEmpty else { return nil }
        let absolute = path.hasPrefix("/") ? path : root.path + "/" + path
        let base = resolved(root.path), target = resolved(absolute)
        guard target.count > base.count, target.starts(with: base) else { return nil }
        return target.dropFirst(base.count).joined(separator: "/")
    }

    /// Path components with `.` and `..` removed and the longest existing prefix resolved, so a deleted file still compares.
    private static func resolved(_ path: String) -> [String] {
        var parts: [String] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(String(part))
            }
        }
        var existing = parts.count
        while existing > 0 {
            if let real = realpath("/" + parts[..<existing].joined(separator: "/"), nil) {
                defer { free(real) }
                return String(cString: real).split(separator: "/").map(String.init) + parts[existing...]
            }
            existing -= 1
        }
        return parts
    }
}
