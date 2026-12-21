import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

/// A config folder with invented transcript files under `projects/<folder name>/`.
struct ConfigFolder {
    let folder = try! TemporaryFolder()
    var url: URL { folder.url }

    /// A conversation of two turns, recorded in `cwd`.
    static func conversation(cwd: String = "/Users/user/projects/resume") -> Data {
        var lines = TranscriptLines()
        for (index, text) in ["Reply with the word ok", "And again"].enumerated() {
            lines.add("user", text, extra: ["cwd": cwd])
            lines.add("assistant", "ok \(index)", extra: ["cwd": cwd])
        }
        return lines.data
    }

    @discardableResult
    func write(_ data: Data, folderName: String, session: String, modified: Date = Date()) throws -> URL {
        let directory = url.appendingPathComponent("projects/\(folderName)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(session + ".jsonl")
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        return file
    }
}

/// Transcript lines with the fields Claude Code writes, for invented conversations.
struct TranscriptLines {
    var lines: [String] = []
    private(set) var last: String?

    @discardableResult
    mutating func add(_ type: String, _ content: String, uuid: String = UUID().uuidString, parent: String?? = .none,
                      extra: [String: Any] = [:]) -> String {
        let message: [String: Any] = type == "user" ? ["role": "user", "content": content]
            : ["id": "m\(uuid)", "role": "assistant", "content": [["type": "text", "text": content]]]
        var value: [String: Any] = ["type": type, "uuid": uuid, "parentUuid": (parent ?? last) ?? NSNull(), "isSidechain": false,
                                    "message": message]
        value.merge(extra) { $1 }
        lines.append(String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self))
        last = uuid
        return uuid
    }

    mutating func raw(_ value: [String: Any]) {
        lines.append(String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self))
    }

    var data: Data { Data(lines.joined(separator: "\n").utf8) }
}

struct TranscriptHistoryTests {
    @Test func folderNames() {
        #expect(TranscriptHistory.folderName(for: "/Users/user/My Proj_v1.2 đường") == "-Users-user-My-Proj-v1-2----ng")
        #expect(TranscriptHistory.folderName(for: "/a/b") == "-a-b")
    }

    @Test func latestByModificationTime() throws {
        let config = ConfigFolder()
        let cwd = URL(fileURLWithPath: "/Users/user/projects/resume")
        let name = TranscriptHistory.folderName(for: cwd.path)
        let data = ConfigFolder.conversation()
        try config.write(data, folderName: name, session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        let newer = try config.write(data, folderName: name, session: "bbbbbbbb-0000-4000-8000-000000000002")
        try config.write(data, folderName: "-Users-user-projects-other", session: "cccccccc-0000-4000-8000-000000000003",
                         modified: Date(timeIntervalSinceNow: 60))

        let latest = try #require(TranscriptHistory.latest(configDirectory: config.url, cwd: cwd))
        #expect(latest.sessionID == "bbbbbbbb-0000-4000-8000-000000000002")
        #expect(latest.file.resolvingSymlinksInPath() == newer.resolvingSymlinksInPath())
    }

    @Test func noTranscript() {
        let config = ConfigFolder()
        #expect(TranscriptHistory.latest(configDirectory: config.url, cwd: URL(fileURLWithPath: "/Users/user/none")) == nil)
    }

    /// Claude Code names the folder after getcwd: links resolved (/var is /private/var) and the name as stored on disk,
    /// which URL paths may give in another normalization.
    @Test func theFolderIsNamedAsClaudeCodeSeesIt() throws {
        let parent = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vibediff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let name = "đường"
        #expect(name.unicodeScalars.count == 5)
        // mkdir keeps the name's bytes; FileManager would store it decomposed.
        #expect((parent.path + "/" + name).withCString { mkdir($0, 0o755) } == 0)
        let parentOnDisk = try #require(parent.withUnsafeFileSystemRepresentation { realpath($0!, nil) }.map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        #expect(parentOnDisk.hasPrefix("/private/") && !parent.path.hasPrefix("/private/"))
        let seen = parentOnDisk + "/" + name

        let config = ConfigFolder()
        try config.write(ConfigFolder.conversation(cwd: seen),
                         folderName: TranscriptHistory.folderName(for: seen), session: "aaaaaaaa-0000-4000-8000-000000000001")
        for path in [parent.path + "/" + name, (parent.path + "/" + name).decomposedStringWithCanonicalMapping] {
            let latest = TranscriptHistory.latest(configDirectory: config.url, cwd: URL(fileURLWithPath: path, isDirectory: true))
            #expect(latest?.sessionID == "aaaaaaaa-0000-4000-8000-000000000001", "\(path.unicodeScalars.count) scalars")
        }
    }

    @Test func onlySessionFilesWithMessages() throws {
        let config = ConfigFolder()
        let cwd = "/Users/user/projects/resume"
        let name = TranscriptHistory.folderName(for: cwd)
        let data = ConfigFolder.conversation()
        try config.write(data, folderName: name, session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        try config.write(data, folderName: name, session: "cccccccc-0000-4000-8000-000000000003", modified: Date(timeIntervalSinceNow: -30))
        // Newer, but no conversation: not a session id, or a session that never got a message.
        try config.write(data, folderName: name, session: "notes", modified: Date(timeIntervalSinceNow: -2))
        try config.write(data, folderName: name, session: "agent-1234")
        let started = "{\"type\": \"queue-operation\", \"cwd\": \"\(cwd)\"}\n{\"type\": \"mode\"}"
        try config.write(Data(started.utf8), folderName: name, session: "bbbbbbbb-0000-4000-8000-000000000002", modified: Date(timeIntervalSinceNow: -5))

        let url = URL(fileURLWithPath: cwd)
        #expect(TranscriptHistory.latest(configDirectory: config.url, cwd: url)?.sessionID == "cccccccc-0000-4000-8000-000000000003")
        // The conversation the window had started, which Continue Last replaces.
        let excluding: Set<String> = ["cccccccc-0000-4000-8000-000000000003"]
        #expect(TranscriptHistory.latest(configDirectory: config.url, cwd: url, excluding: excluding)?.sessionID
            == "aaaaaaaa-0000-4000-8000-000000000001")
    }

    @Test func theCwdIsCheckedForEveryFolder() throws {
        // "/x/my-app", "/x/my_app" and "/x/my.app" share one folder name.
        let config = ConfigFolder()
        let name = TranscriptHistory.folderName(for: "/x/my-app")
        try config.write(ConfigFolder.conversation(cwd: "/x/my-app"), folderName: name,
                         session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        try config.write(ConfigFolder.conversation(cwd: "/x/my_app"), folderName: name,
                         session: "bbbbbbbb-0000-4000-8000-000000000002")
        #expect(TranscriptHistory.latest(configDirectory: config.url, cwd: URL(fileURLWithPath: "/x/my-app"))?.sessionID
            == "aaaaaaaa-0000-4000-8000-000000000001")
        #expect(TranscriptHistory.latest(configDirectory: config.url, cwd: URL(fileURLWithPath: "/x/my.app")) == nil)
    }

    @Test func longPathsByPrefixAndCwd() throws {
        let config = ConfigFolder()
        let path = "/Users/user/" + String(repeating: "deep/", count: 58)
        #expect(path.count >= 300)
        let cwd = URL(fileURLWithPath: path)
        let prefix = String(TranscriptHistory.folderName(for: cwd.path).prefix(200))
        try config.write(ConfigFolder.conversation(cwd: cwd.path), folderName: prefix + "-abc",
                         session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        try config.write(ConfigFolder.conversation(cwd: cwd.path + "other"), folderName: prefix + "-zzz",
                         session: "bbbbbbbb-0000-4000-8000-000000000002")

        let latest = try #require(TranscriptHistory.latest(configDirectory: config.url, cwd: cwd))
        #expect(latest.sessionID == "aaaaaaaa-0000-4000-8000-000000000001")
    }
}
