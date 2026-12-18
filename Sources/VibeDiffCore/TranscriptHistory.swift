import Foundation

/// One earlier message of a conversation, as read from Claude Code's transcript file.
public enum HistoryEntry: Equatable, Sendable { case user(String), message(IncomingMessage) }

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

    /// The newest transcript of the folder; `cwd` is also tried with symbolic links resolved, as Claude Code sees it.
    public static func latest(configDirectory: URL, cwd: URL) -> (sessionID: String, file: URL)? {
        let projects = configDirectory.appendingPathComponent("projects", isDirectory: true)
        let paths = Set([cwd.standardizedFileURL.path, cwd.resolvingSymlinksInPath().path])
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        var newest: (date: Date, file: URL)?
        for path in paths {
            let name = folderName(for: path)
            let folders: [String]
            if name.utf16.count <= nameLimit {
                folders = names.contains(name) ? [name] : []
            } else {
                let prefix = String(name.prefix(nameLimit)) + "-"
                folders = names.filter { $0.hasPrefix(prefix) }
            }
            for folder in folders {
                let files = transcripts(in: projects.appendingPathComponent(folder, isDirectory: true))
                guard let latest = files.max(by: { $0.date < $1.date }) else { continue }
                if name.utf16.count > nameLimit, !paths.contains(firstCwd(in: latest.file) ?? "") { continue }
                if newest.map({ latest.date > $0.date }) ?? true { newest = latest }
            }
        }
        return newest.map { ($0.file.deletingPathExtension().lastPathComponent, $0.file) }
    }

    /// The conversation as it was shown: from the leaf back to the start, without side chains and meta entries; the last
    /// `limit` entries. Throws only when the file cannot be read.
    public static func entries(in file: URL, limit: Int = 2_000) throws -> [HistoryEntry] {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let lines = Self.lines(data)
        let decoder = JSONDecoder()
        var nodes: [String: (parent: String?, line: Int, shown: Bool)] = [:]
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
            nodes[uuid] = (header.parentUuid, index, isConversation && header.isSidechain != true && header.isMeta != true)
            if isConversation {
                lastConversation = uuid
                // A turn written after the last leaf, such as one cut off by a crash, comes after it.
                leaf = nil
            }
        }
        var chain: [Int] = []
        var visited = Set<String>()
        var next = (leaf.flatMap { nodes[$0] == nil ? nil : $0 }) ?? lastConversation
        while let uuid = next, let node = nodes[uuid], visited.insert(uuid).inserted {
            if node.shown { chain.append(node.line) }
            next = node.parent
        }
        var entries: [HistoryEntry] = []
        for line in chain where entries.count < limit {
            if let entry = entry(data[lines[line]], decoder: decoder) { entries.append(entry) }
        }
        return entries.reversed()
    }

    // MARK: - Lines

    /// A field of an unexpected type reads as missing, so one odd field does not cut the chain of parents.
    private struct Header: Decodable {
        let type: String?, uuid: String?, parentUuid: String?, isSidechain: Bool?, isMeta: Bool?, leafUuid: String?

        enum CodingKeys: String, CodingKey { case type, uuid, parentUuid, isSidechain, isMeta, leafUuid }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try? container.decode(String.self, forKey: .type)
            uuid = try? container.decode(String.self, forKey: .uuid)
            parentUuid = try? container.decode(String.self, forKey: .parentUuid)
            isSidechain = try? container.decode(Bool.self, forKey: .isSidechain)
            isMeta = try? container.decode(Bool.self, forKey: .isMeta)
            leafUuid = try? container.decode(String.self, forKey: .leafUuid)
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

    /// The entry in the shape Claude Code prints on stdout, decoded by the same code.
    private static func entry(_ line: Data, decoder: JSONDecoder) -> HistoryEntry? {
        guard let entry = try? decoder.decode(Conversation.self, from: line) else { return nil }
        var printed: [String: JSONValue] = ["type": .string(entry.type), "message": entry.message]
        if let result = entry.toolUseResult { printed["tool_use_result"] = result }
        if let error = entry.error?.stringValue { printed["error"] = .string(error) }
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(JSONValue.object(printed)) else { return nil }
        switch IncomingMessage(line: data) {
        case .userNote(.plain(let text)): return .user(typed(text))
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

    private static func transcripts(in folder: URL) -> [(date: Date, file: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "jsonl",
                  let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true, let date = values.contentModificationDate else { return nil }
            return (date, file)
        }
    }

    private struct Cwd: Decodable { let cwd: String? }

    /// The folder recorded in the file's first entry that has one.
    private static func firstCwd(in file: URL) -> String? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        let decoder = JSONDecoder()
        let marker = Data("\"cwd\"".utf8)
        for line in lines(data) where data[line].range(of: marker) != nil {
            if let cwd = (try? decoder.decode(Cwd.self, from: data[line]))?.cwd { return cwd }
        }
        return nil
    }
}
