import Foundation

/// Finds Claude Code's own transcript files, `<config>/projects/<folder name>/<session id>.jsonl`, to tell which account a
/// project has conversations with. Their format is internal to Claude Code: lines that cannot be read are skipped.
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

    /// The newest session of the folder that has a message and was recorded in that folder. The folder is named after
    /// `cwd` as Claude Code's getcwd gives it, links resolved and names as stored on disk, then after `cwd` as given.
    /// `excluding`: session ids to pass over, such as one this window started.
    public static func latest(configDirectory: URL, cwd: URL, excluding: Set<String> = []) -> (sessionID: String, file: URL)? {
        let (paths, files) = recorded(configDirectory, cwd), excluded = Set(excluding.map { $0.lowercased() })
        return files.first { !excluded.contains(id(of: $0.file).lowercased()) && isConversation($0.file, in: paths, needsCwd: $0.isCut) }.map { (id(of: $0.file), $0.file) }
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

    /// The path as getcwd would give it in that folder; nil when it does not exist.
    static func pathOnDisk(_ url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { path -> String? in
            guard let path, let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    // MARK: - Lines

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
