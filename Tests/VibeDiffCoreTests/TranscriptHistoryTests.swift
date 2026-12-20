import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

/// A config folder with invented transcript files under `projects/<folder name>/`.
struct ConfigFolder {
    let folder = try! TemporaryFolder()
    var url: URL { folder.url }

    static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Fixture.directory.appendingPathComponent(name + ".jsonl"))
    }

    /// The fixture's lines with its recorded folder replaced by `cwd`.
    static func fixture(_ name: String, cwd: String) throws -> Data {
        let text = String(decoding: try fixture(name), as: UTF8.self)
        let recorded = try #require(text.firstMatch(of: /"cwd": "([^"]*)"/)?.1)
        return Data(text.replacingOccurrences(of: "\"cwd\": \"\(recorded)\"", with: "\"cwd\": \"\(cwd)\"").utf8)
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

/// What each entry stands for, in one line.
func describe(_ entries: [HistoryEntry]) -> [String] {
    entries.map { entry in
        switch entry {
        case .user(let text): return "user: \(text)"
        case .message(.assistant(let block)):
            switch block.block {
            case .text(let text): return "text: \(text)"
            case .thinking(let text): return "thinking: \(text)"
            case .toolUse(_, let name, _): return "tool: \(name)"
            case .other(let type): return "other: \(type)"
            }
        case .message(.toolResults(let results, _)): return "results: \(results.count)"
        case .message(.notice(.informational(let text))): return "note: \(text)"
        case .message(.notice(.compacted)): return "compacted"
        case .message(.userNote(.plain(let text))): return "user note: \(text.prefix(40))"
        case .message(let message): return "message: \(message)"
        }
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
        let data = try ConfigFolder.fixture("transcript_resume_three_turns")
        try config.write(data, folderName: name, session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        let newer = try config.write(data, folderName: name, session: "bbbbbbbb-0000-4000-8000-000000000002")
        try config.write(data, folderName: "-Users-user-projects-other", session: "cccccccc-0000-4000-8000-000000000003",
                         modified: Date(timeIntervalSinceNow: 60))

        let latest = try #require(TranscriptHistory.latest(configDirectory: config.url, cwd: cwd))
        #expect(latest.sessionID == "bbbbbbbb-0000-4000-8000-000000000002")
        #expect(latest.file.resolvingSymlinksInPath() == newer.resolvingSymlinksInPath())
    }

    @Test func theConversationsOfAFolder() throws {
        let config = ConfigFolder(), cwd = URL(fileURLWithPath: "/Users/user/projects/shop"), name = TranscriptHistory.folderName(for: cwd.path)
        func write(_ number: Int, _ make: (inout TranscriptLines) -> Void) throws {
            var lines = TranscriptLines()
            make(&lines)
            try config.write(lines.data, folderName: name, session: "aaaaaaaa-0000-4000-8000-00000000000\(number)", modified: Date(timeIntervalSinceNow: TimeInterval(-60 * number)))
        }
        let here = ["cwd": cwd.path]
        try write(1) { $0.add("user", "Change the prices", extra: here) }
        try write(2) {
            $0.add("user", "Note", extra: ["cwd": cwd.path, "isMeta": true])
            $0.add("user", "<command-name>/clear</command-name><command-args></command-args>", extra: here)
            $0.add("user", "Add\n  coupons", extra: here)
        }
        try write(3) {
            $0.add("user", "Fix the total", extra: here)
            $0.raw(["type": "ai-title", "aiTitle": "Cart total", "sessionId": "x"])
            $0.raw(["type": "ai-title", "aiTitle": "Wrong cart total", "sessionId": "x"])
        }
        try write(4) {
            $0.add("user", "Fix the menu", extra: here)
            $0.raw(["type": "custom-title", "customTitle": "Menu", "sessionId": "x"])
            $0.raw(["type": "ai-title", "aiTitle": "Other", "sessionId": "x"])
        }
        // Nothing was said, and another folder.
        try write(5) { $0.raw(["type": "ai-title", "aiTitle": "Empty"]) }
        try write(6) { $0.add("user", "Elsewhere", extra: ["cwd": "/Users/user/projects/shop!"]) }
        try write(7) { $0.add("user", "<command-name>/clear</command-name>", extra: here) }
        let found = TranscriptHistory.conversations(configDirectory: config.url, cwd: cwd)
        #expect(found.map(\.title) == ["Change the prices", "Add coupons", "Wrong cart total", "Menu", "/clear"])
        #expect(found.map { $0.id.last } == ["1", "2", "3", "4", "7"] && TranscriptHistory.conversations(configDirectory: config.url, cwd: cwd, limit: 2).count == 2)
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
        try config.write(try ConfigFolder.fixture("transcript_resume_three_turns", cwd: seen),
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
        let data = try ConfigFolder.fixture("transcript_resume_three_turns")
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
        try config.write(try ConfigFolder.fixture("transcript_resume_three_turns", cwd: "/x/my-app"), folderName: name,
                         session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        try config.write(try ConfigFolder.fixture("transcript_resume_three_turns", cwd: "/x/my_app"), folderName: name,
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
        try config.write(try ConfigFolder.fixture("transcript_resume_three_turns", cwd: cwd.path), folderName: prefix + "-abc",
                         session: "aaaaaaaa-0000-4000-8000-000000000001", modified: Date(timeIntervalSinceNow: -60))
        try config.write(try ConfigFolder.fixture("transcript_resume_three_turns", cwd: cwd.path + "other"), folderName: prefix + "-zzz",
                         session: "bbbbbbbb-0000-4000-8000-000000000002")

        let latest = try #require(TranscriptHistory.latest(configDirectory: config.url, cwd: cwd))
        #expect(latest.sessionID == "aaaaaaaa-0000-4000-8000-000000000001")
    }

    @Test func rebuildsTurns() throws {
        let file = Fixture.directory.appendingPathComponent("transcript_resume_three_turns.jsonl")
        #expect(describe(try TranscriptHistory.entries(in: file)) == [
            "user: Reply with the word ok", "text: ok",
            "user: Reply with the word ok again", "text: ok",
            "user: Reply with the word ok a third time", "text: ok",
        ])
    }

    @Test func rebuildsToolCalls() throws {
        let file = Fixture.directory.appendingPathComponent("transcript_tool_allowed.jsonl")
        let entries = try TranscriptHistory.entries(in: file)
        #expect(describe(entries) == ["user: [[WRITE]] Create a file a.txt containing hi", "text: Writing the file.", "tool: Write",
                                      "results: 1", "text: Done."])

        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/Users/user/projects/tool_allowed"))
        let changes = transcript.load(entries)
        #expect(changes == (0..<5).map { .inserted($0) })
        let contents = transcript.items.map(\.content)
        #expect(contents.count == 5)
        #expect(contents.first == .user("[[WRITE]] Create a file a.txt containing hi", queued: false))
        #expect(contents[1] == .text("Writing the file.", streaming: false))
        guard case .tools(let calls) = contents[2], let call = calls.first else {
            Issue.record("no tool line: \(contents)")
            return
        }
        #expect(call.name == "Write" && call.input["file_path"] == "a.txt" && call.status == .succeeded)
        #expect(call.details?["type"] == "create")
        #expect(contents[3] == .text("Done.", streaming: false))
        #expect(contents.last == .divider("Continued"))
    }

    @Test func skipsUnreadableLines() throws {
        let folder = try TemporaryFolder()
        var lines = String(decoding: try ConfigFolder.fixture("transcript_resume_three_turns"), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        lines.insert("{not json", at: 25)
        lines.insert("{\"type\": \"user\", \"uuid\": 7}", at: 26)
        let file = folder.url.appendingPathComponent("t.jsonl")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        #expect(describe(try TranscriptHistory.entries(in: file)).count == 6)
    }

    @Test func followsTheLeafPastSidechainsAndMeta() throws {
        let folder = try TemporaryFolder()
        func entry(_ uuid: String, _ parent: String?, _ type: String, _ content: String, extra: String = "") -> String {
            let parentText = parent.map { "\"\($0)\"" } ?? "null"
            let message = type == "user" ? "{\"role\": \"user\", \"content\": \"\(content)\"}"
                : "{\"id\": \"m\(uuid)\", \"role\": \"assistant\", \"content\": [{\"type\": \"text\", \"text\": \"\(content)\"}]}"
            let side = extra.contains("isSidechain") ? "" : ", \"isSidechain\": false"
            return "{\"type\": \"\(type)\", \"uuid\": \"\(uuid)\", \"parentUuid\": \(parentText)\(side)\(extra), \"message\": \(message)}"
        }
        let lines = [
            entry("1", nil, "user", "first"),
            entry("2", "1", "user", "caveat", extra: ", \"isMeta\": true, \"timestamp\": 5, \"cwd\": [1]"),
            entry("3", "2", "assistant", "answer", extra: ", \"isMeta\": \"no\""),
            entry("4", "3", "assistant", "abandoned branch"),
            entry("5", "3", "user", "<command-name>/model</command-name>\\n<command-message>model</command-message>\\n<command-args>opus</command-args>"),
            entry("6", "5", "assistant", "side", extra: ", \"isSidechain\": true"),
            entry("7", "5", "assistant", "kept"),
            "{\"type\": \"last-prompt\", \"leafUuid\": \"7\"}",
            "{\"type\": \"mode\"}",
        ]
        let file = folder.url.appendingPathComponent("t.jsonl")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        #expect(describe(try TranscriptHistory.entries(in: file)) == ["user: first", "text: answer", "user: /model opus", "text: kept"])
        #expect(describe(try TranscriptHistory.entries(in: file, limit: 2))
            == ["note: Older messages are not shown.", "user: /model opus", "text: kept"])

        // A side chain written after the leaf never becomes the leaf.
        let side = lines + [entry("9", "6", "assistant", "agent work", extra: ", \"isSidechain\": true")]
        try Data(side.joined(separator: "\n").utf8).write(to: file)
        #expect(describe(try TranscriptHistory.entries(in: file)) == ["user: first", "text: answer", "user: /model opus", "text: kept"])

        // A turn cut off before its last-prompt entry still shows.
        let crashed = lines + [entry("8", "7", "user", "after the crash")]
        try Data(crashed.joined(separator: "\n").utf8).write(to: file)
        #expect(describe(try TranscriptHistory.entries(in: file)).last == "user: after the crash")
    }

    @Test func anOddFieldDoesNotHideTheEntry() throws {
        let folder = try TemporaryFolder()
        let line = "{\"type\": \"assistant\", \"uuid\": \"1\", \"parentUuid\": null, \"error\": {\"kind\": \"new\"}, "
            + "\"message\": {\"id\": \"m1\", \"role\": \"assistant\", \"content\": [{\"type\": \"text\", \"text\": \"hello\"}]}}"
        let file = folder.url.appendingPathComponent("t.jsonl")
        try Data(line.utf8).write(to: file)
        #expect(describe(try TranscriptHistory.entries(in: file)) == ["text: hello"])
    }

    /// No recording has /compact in a transcript file. Assumed from stdout (15 #43–#44) and Claude Code's transcripts:
    /// a `system` `compact_boundary` entry with no parent and a `logicalParentUuid`, then the summary as a `user` entry
    /// with `isCompactSummary`, then the conversation goes on from the summary.
    @Test func compactionShowsAsInTheLiveChat() throws {
        var lines = TranscriptLines()
        let before = lines.add("user", "old question")
        lines.add("assistant", "old answer")
        let boundary = UUID().uuidString
        lines.raw(["type": "system", "subtype": "compact_boundary", "uuid": boundary, "parentUuid": NSNull(), "logicalParentUuid": before,
                   "content": "Conversation compacted"])
        let summary = "This session is being continued from a previous conversation that ran out of context."
        lines.add("user", summary, parent: boundary, extra: ["isCompactSummary": true, "isVisibleInTranscriptOnly": true])
        lines.add("user", "new question")
        lines.add("assistant", "new answer")
        let folder = try TemporaryFolder()
        let file = folder.url.appendingPathComponent("t.jsonl")
        try lines.data.write(to: file)

        let entries = try TranscriptHistory.entries(in: file)
        #expect(describe(entries) == ["compacted", "user note: \(summary.prefix(40))", "user: new question", "text: new answer"])
        var transcript = ChatTranscript(root: folder.url)
        _ = transcript.load(entries)
        #expect(transcript.items.map(\.content) == [
            .divider("Conversation compacted"), .note(.compacted, summary), .user("new question", queued: false),
            .text("new answer", streaming: false), .divider("Continued"),
        ])

        // Without the flag, the entry right after the boundary is still the summary.
        var unflagged = TranscriptLines()
        let mark = UUID().uuidString
        unflagged.raw(["type": "system", "subtype": "compact_boundary", "uuid": mark, "parentUuid": NSNull()])
        unflagged.add("user", summary, parent: mark)
        unflagged.add("assistant", "after")
        try unflagged.data.write(to: file)
        #expect(describe(try TranscriptHistory.entries(in: file)) == ["compacted", "user note: \(summary.prefix(40))", "text: after"])
    }

    @Test func aLongHistoryKeepsTheNewestText() throws {
        var lines = TranscriptLines()
        for turn in 1...30 {
            lines.add("user", "question \(turn)")
            lines.add("assistant", String(repeating: "a", count: 1_000))
        }
        let folder = try TemporaryFolder()
        let file = folder.url.appendingPathComponent("t.jsonl")
        try lines.data.write(to: file)
        let entries = describe(try TranscriptHistory.entries(in: file, textLimit: 10_000))
        #expect(entries.first == "note: Older messages are not shown.")
        // Whole turns of 1,011 characters: 9 fit.
        #expect(entries.count == 1 + 18 && entries[1] == "user: question 22" && entries.last?.hasPrefix("text: aaa") == true)
        #expect(TranscriptHistory.textLimit == 500_000)
        #expect(!describe(try TranscriptHistory.entries(in: file)).contains("note: Older messages are not shown."))
    }

    @Test func aMissingFileThrows() {
        #expect(throws: (any Error).self) {
            try TranscriptHistory.entries(in: URL(fileURLWithPath: "/nonexistent/t.jsonl"))
        }
    }

    @Test func loadingNothingSaysSo() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/tmp"))
        _ = transcript.addUser("typed while starting", queued: false)
        let changes = transcript.load([])
        #expect(changes == [.inserted(0)])
        #expect(transcript.items.map(\.content) == [
            .note(.info, "Earlier messages could not be shown."), .user("typed while starting", queued: false),
        ])
    }

    @Test func historyGoesAboveWhatIsThere() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/tmp"))
        _ = transcript.addUser("typed while starting", queued: false)
        let toolUse = IncomingMessage.assistant(AssistantBlock(
            messageID: "m1", block: .toolUse(id: "t1", name: "Bash", input: .object(["command": "sleep 100"])), parentToolUseID: nil,
            isSynthetic: false, isAborted: false, error: nil, apiError: nil))
        var checked = CheckedTranscript(transcript: transcript)
        checked.change { $0.load([.user("earlier"), .message(toolUse)]) }
        let contents = checked.contents
        #expect(contents.count == 4)
        #expect(contents[0] == .user("earlier", queued: false))
        // A call with no result in the file never finished.
        guard case .tools(let calls) = contents[1] else {
            Issue.record("no tool line")
            return
        }
        #expect(calls.first?.status == .failed)
        #expect(contents[2] == .divider("Continued"))
        #expect(contents[3] == .user("typed while starting", queued: false))
        #expect(Set(checked.transcript.items.map(\.id)).count == 4)
    }
}
