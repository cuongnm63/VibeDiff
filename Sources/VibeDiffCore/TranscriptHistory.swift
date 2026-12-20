import Foundation

/// One earlier message of a conversation, as read from Claude Code's transcript file.
public enum HistoryEntry: Equatable, Sendable { case user(String), message(IncomingMessage) }

/// One that can be resumed.
public struct EarlierConversation: Equatable, Sendable {
    public let id: String
    public let file: URL
    public let date: Date
    /// Its name, or the first message.
    public let title: String
}

/// Reads Claude Code's own transcript files, `<config>/projects/<folder name>/<session id>.jsonl`. Their format is internal
/// to Claude Code: lines that cannot be read are skipped.
public enum TranscriptHistory {
    /// Claude Code cuts longer names and appends a hash, which cannot be computed here.
    static let nameLimit = 200

    /// Every UTF-16 unit but A–Z, a–z and 0–9 becomes "-", as Claude Code's JavaScript replace does.
    public static func folderName(for path: String) -> String {
        String(decoding: path.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
    }

    /// Characters of earlier messages shown at most; the newest are kept.
    public static let textLimit = 500_000
    static let olderNotShown = "Older messages are not shown."

    /// The newest session of the folder that has a message and was recorded in that folder. The folder is named after
    /// `cwd` as Claude Code's getcwd gives it, links resolved and names as stored on disk, then after `cwd` as given.
    /// `excluding`: session ids to pass over, such as one this window started.
    public static func latest(configDirectory: URL, cwd: URL, excluding: Set<String> = []) -> (sessionID: String, file: URL)? {
        let (paths, files) = recorded(configDirectory, cwd), excluded = Set(excluding.map { $0.lowercased() })
        return files.first { !excluded.contains(id(of: $0.file).lowercased()) && isConversation($0.file, in: paths, needsCwd: $0.isCut) }.map { (id(of: $0.file), $0.file) }
    }

    /// The folder's conversations, newest first.
    public static func conversations(configDirectory: URL, cwd: URL, limit: Int = 200) -> [EarlierConversation] {
        let (paths, files) = recorded(configDirectory, cwd)
        return files.lazy.compactMap { found in
            title(of: found.file, in: paths, needsCwd: found.isCut).map { EarlierConversation(id: id(of: found.file), file: found.file, date: found.date, title: $0) }
        }.prefix(limit).map(\.self)
    }

    private static func id(of file: URL) -> String { file.deletingPathExtension().lastPathComponent }

    /// Files that can belong to `cwd`, newest first. `isCut`: their folder's name can also be another one's, so they have to name `cwd` themselves.
    private static func recorded(_ configDirectory: URL, _ cwd: URL) -> (paths: [String], files: [(date: Date, file: URL, isCut: Bool)]) {
        let projects = configDirectory.appendingPathComponent("projects", isDirectory: true)
        var paths: [String] = []
        for path in [pathOnDisk(cwd), cwd.standardizedFileURL.path].compactMap({ $0 }) where !paths.contains(path) {
            paths.append(path)
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        var files: [(date: Date, file: URL, isCut: Bool)] = [], looked = Set<String>()
        for path in paths {
            let name = folderName(for: path)
            let isCut = name.utf16.count > nameLimit
            let prefix = String(name.prefix(nameLimit)) + "-"
            for folder in names where (isCut ? folder.hasPrefix(prefix) : folder == name) && looked.insert(folder).inserted {
                files += sessions(in: projects.appendingPathComponent(folder, isDirectory: true)).map { ($0.date, $0.file, isCut) }
            }
        }
        return (paths, files.sorted { $0.date > $1.date })
    }

    private struct Title: Decodable { let type: String, customTitle: String?, aiTitle: String? }
    /// Titles are written again and again, so the last part of a file has them.
    private static let titleArea = 131_072

    /// nil: no conversation of this folder.
    private static func title(of file: URL, in paths: [String], needsCwd: Bool) -> String? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        let decoder = JSONDecoder()
        var cwd: String?, first: String?, command: String?, hasMessage = false, start = data.startIndex
        while start < data.endIndex, first == nil || cwd == nil {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex, line = data[start..<end]
            start = min(end + 1, data.endIndex)
            guard let header = try? decoder.decode(Header.self, from: line) else { continue }
            if cwd == nil { cwd = header.cwd }
            guard header.type == "user" || header.type == "assistant", header.isSidechain != true else { continue }
            hasMessage = true
            guard first == nil, header.type == "user", header.isMeta != true, case .user(let text)? = entry(line, decoder: decoder, isSummary: header.isCompactSummary == true) else { continue }
            let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)
            // `/clear` says little about what follows.
            if words.hasPrefix("/"), !words.contains(" ") { command = command ?? String(words) } else if !words.isEmpty { first = String(words) }
        }
        guard hasMessage, cwd.map(paths.contains) ?? !needsCwd else { return nil }
        var custom: String?, made: String?
        let tail = data.suffix(titleArea), mark = Data("-title\"".utf8)
        for line in lines(tail).reversed() where tail[line].range(of: mark) != nil {
            guard let title = try? decoder.decode(Title.self, from: tail[line]) else { continue }
            if title.type == "custom-title", custom == nil { custom = title.customTitle }
            if title.type == "ai-title", made == nil { made = title.aiTitle }
        }
        return [custom, made, first, command].compactMap(\.self).first { !$0.isEmpty } ?? "Untitled"
    }

    /// The path as getcwd would give it in that folder; nil when it does not exist.
    static func pathOnDisk(_ url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { path -> String? in
            guard let path, let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    /// The conversation as it was shown: from the leaf back to the start or to a compaction, without side chains and meta
    /// entries. At most `limit` entries and about `textLimit` characters, the newest; a note says when older ones are left
    /// out. Throws only when the file cannot be read.
    public static func entries(in file: URL, limit: Int = 2_000, textLimit: Int = textLimit) throws -> [HistoryEntry] {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let lines = Self.lines(data)
        let decoder = JSONDecoder()
        var nodes: [String: Node] = [:]
        var lastConversation: String?
        var leaf: String?
        for (index, line) in lines.enumerated() {
            guard let header = try? decoder.decode(Header.self, from: data[line]) else { continue }
            if header.type == "last-prompt", let leafUuid = header.leafUuid {
                leaf = leafUuid
                continue
            }
            guard let uuid = header.uuid else { continue }
            let isConversation = header.type == "user" || header.type == "assistant"
            let kind: Node.Kind = isConversation && header.isSidechain != true && header.isMeta != true ? .shown
                : header.type == "system" && header.subtype == "compact_boundary" ? .boundary : .hidden
            nodes[uuid] = Node(parent: header.parentUuid, line: index, kind: kind, isSummary: header.isCompactSummary == true)
            if isConversation, header.isSidechain != true {
                lastConversation = uuid
                // A turn written after the last leaf, such as one cut off by a crash, comes after it.
                leaf = nil
            }
        }
        var newestFirst: [HistoryEntry] = []
        var text = 0
        var visited = Set<String>()
        var next = (leaf.flatMap { nodes[$0] == nil ? nil : $0 }) ?? lastConversation
        while let uuid = next, let node = nodes[uuid], visited.insert(uuid).inserted {
            next = node.parent
            let entry: HistoryEntry?
            switch node.kind {
            case .hidden: continue
            case .boundary: entry = .message(.notice(.compacted))
            case .shown:
                let isSummary = node.isSummary || node.parent.flatMap { nodes[$0] }?.kind == .boundary
                entry = Self.entry(data[lines[node.line]], decoder: decoder, isSummary: isSummary)
            }
            guard let entry else { continue }
            let size = visibleLength(entry)
            if newestFirst.count >= limit || (!newestFirst.isEmpty && text + size > textLimit) {
                newestFirst.append(.message(.notice(.informational(olderNotShown))))
                break
            }
            newestFirst.append(entry)
            text += size
        }
        return newestFirst.reversed()
    }

    // MARK: - Lines

    private struct Node {
        enum Kind { case shown, boundary, hidden }
        let parent: String?, line: Int, kind: Kind, isSummary: Bool
    }

    /// A field of an unexpected type reads as missing, so one odd field does not cut the chain of parents.
    private struct Header: Decodable {
        let type: String?, subtype: String?, uuid: String?, parentUuid: String?, isSidechain: Bool?, isMeta: Bool?
        let isCompactSummary: Bool?, leafUuid: String?, cwd: String?

        enum CodingKeys: String, CodingKey { case type, subtype, uuid, parentUuid, isSidechain, isMeta, isCompactSummary, leafUuid, cwd }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try? container.decode(String.self, forKey: .type)
            subtype = try? container.decode(String.self, forKey: .subtype)
            uuid = try? container.decode(String.self, forKey: .uuid)
            parentUuid = try? container.decode(String.self, forKey: .parentUuid)
            isSidechain = try? container.decode(Bool.self, forKey: .isSidechain)
            isMeta = try? container.decode(Bool.self, forKey: .isMeta)
            isCompactSummary = try? container.decode(Bool.self, forKey: .isCompactSummary)
            leafUuid = try? container.decode(String.self, forKey: .leafUuid)
            cwd = try? container.decode(String.self, forKey: .cwd)
        }
    }

    private struct Conversation: Decodable {
        let type: String, message: JSONValue, toolUseResult: JSONValue?, error: JSONValue?
    }

    private static func lines(_ data: Data) -> [Range<Data.Index>] {
        var ranges: [Range<Data.Index>] = []
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            if end > start { ranges.append(start..<end) }
            start = end + 1
        }
        return ranges
    }

    /// The entry in the shape Claude Code prints on stdout, decoded by the same code. A compaction summary stays a note,
    /// as in the live chat.
    private static func entry(_ line: Data, decoder: JSONDecoder, isSummary: Bool) -> HistoryEntry? {
        guard let entry = try? decoder.decode(Conversation.self, from: line) else { return nil }
        var printed: [String: JSONValue] = ["type": .string(entry.type), "message": entry.message]
        if let result = entry.toolUseResult { printed["tool_use_result"] = result }
        if let error = entry.error?.stringValue { printed["error"] = .string(error) }
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(JSONValue.object(printed)) else { return nil }
        switch IncomingMessage(line: data) {
        case .userNote(.plain(let text)) where !isSummary: return .user(typed(ChatContext.stripped(from: text)))
        case .unknown, .unreadable: return nil
        case let message: return .message(message)
        }
    }

    /// A slash command is stored as tags; the person typed "/name arguments".
    private static func typed(_ text: String) -> String {
        guard let name = tag("command-name", in: text) else { return text }
        let arguments = tag("command-args", in: text) ?? ""
        let command = name.hasPrefix("/") ? name : "/" + name
        return arguments.isEmpty ? command : command + " " + arguments
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Characters an entry shows; a tool call shows one short line.
    private static func visibleLength(_ entry: HistoryEntry) -> Int {
        switch entry {
        case .user(let text), .message(.userNote(.plain(let text))), .message(.userNote(.commandOutput(let text))): text.utf16.count
        case .message(.assistant(let block)):
            switch block.block {
            case .text(let text): text.utf16.count
            case .toolUse: 80
            case .thinking, .other: 0
            }
        default: 0
        }
    }

    /// Files named by a session id.
    private static func sessions(in folder: URL) -> [(date: Date, file: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "jsonl", UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true, let date = values.contentModificationDate else { return nil }
            return (date, file)
        }
    }

    /// The file has a user or assistant entry, and the folder it records, if any, is one of `paths`.
    private static func isConversation(_ file: URL, in paths: [String], needsCwd: Bool) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        let decoder = JSONDecoder()
        var hasMessage = false
        var cwd: String?
        for line in lines(data) {
            guard let header = try? decoder.decode(Header.self, from: data[line]) else { continue }
            if cwd == nil { cwd = header.cwd }
            if (header.type == "user" || header.type == "assistant") && header.isSidechain != true { hasMessage = true }
            if hasMessage, cwd != nil { break }
        }
        guard hasMessage else { return false }
        // String equality ignores the normalization, as the file system does.
        guard let cwd else { return !needsCwd }
        return paths.contains(cwd)
    }
}
