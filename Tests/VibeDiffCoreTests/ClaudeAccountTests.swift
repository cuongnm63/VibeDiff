import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct ClaudeAccountTests {
    private let work = ClaudeAccount(id: "1", name: "Work", folder: "/h/.claude-work")

    @Test func theAccountsOwnLoginCounts() {
        let shell = ["PATH": "/bin", "ANTHROPIC_API_KEY": "k", "ANTHROPIC_AUTH_TOKEN": "t", "ANTHROPIC_BASE_URL": "u", "CLAUDE_CODE_OAUTH_TOKEN": "o",
                     "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CONFIG_DIR": "/other", "ANTHROPIC_MODEL": "m"]
        #expect(work.environment(from: shell) == ["PATH": "/bin", "CLAUDE_CONFIG_DIR": "/h/.claude-work", "ANTHROPIC_MODEL": "m"])
        let launch = ClaudeLaunch(executable: URL(fileURLWithPath: "/bin/claude"), folder: URL(fileURLWithPath: "/p"), environment: shell, session: .continueLast)
        #expect(launch.using(nil) == launch)
        #expect(launch.using(work).configDirectory.path == "/h/.claude-work" && launch.using(work).session == .continueLast)
    }

    @Test(arguments: [("Work", "work"), ("Công ty Đỏ", "cong-ty-do"), ("../../etc", "etc"), ("日本", "account"), ("a'b c", "a-b-c")])
    func foldersHavePlainNames(name: String, end: String) {
        #expect(ClaudeAccount.folder(named: name, home: "/h") == "/h/.claude-" + end)
    }

    @Test func theLoginCommandIsQuoted() {
        let launch = ClaudeLaunch(executable: URL(fileURLWithPath: "/opt/my tools/claude"), folder: URL(fileURLWithPath: "/p"), environment: [:], session: .continueLast)
        #expect(launch.loginCommand == "env -u CLAUDE_CONFIG_DIR '/opt/my tools/claude' auth login")
        let odd = ClaudeAccount(id: "1", name: "x", folder: "/h/it's; rm")
        #expect(launch.using(odd).loginCommand == "env CLAUDE_CONFIG_DIR='/h/it'\\''s; rm' '/opt/my tools/claude' auth login")
    }

    @Test func theVersionIsInTheNameOfTheInstalledFile() throws {
        let folder = try TemporaryFolder(), versions = folder.url.appendingPathComponent("versions"), command = folder.url.appendingPathComponent("it's claude")
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        try Data().write(to: versions.appendingPathComponent("2.1.352"))
        try FileManager.default.createSymbolicLink(at: command, withDestinationURL: versions.appendingPathComponent("2.1.352"))
        func launch(_ url: URL) -> ClaudeLaunch { ClaudeLaunch(executable: url, folder: folder.url, environment: [:], session: .continueLast) }
        #expect(launch(command).installedVersion == "2.1.352" && launch(URL(fileURLWithPath: "/opt/claude")).installedVersion == nil)
        #expect(launch(command).updateCommand == "'\(folder.url.path)/it'\\''s claude' update")
    }

    /// A stand-in for `claude auth status`.
    private func login(_ script: String, timeout: Duration = .seconds(15)) async throws -> ClaudeLogin? {
        let folder = try TemporaryFolder()
        defer { withExtendedLifetime(folder) {} }
        let file = folder.url.appendingPathComponent("claude")
        try "#!/bin/sh\n[ \"$1 $2\" = \"auth status\" ] || exit 9\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return await ClaudeLaunch(executable: file, folder: folder.url, environment: [:], session: .continueLast).using(work).login(timeout: timeout)
    }

    @Test func asksWhoIsLoggedIn() async throws {
        #expect(try await login(#"echo '{"authMethod":"claude.ai","email":"'"$CLAUDE_CONFIG_DIR"'"}'"#) == ClaudeLogin(isLoggedIn: true, email: "/h/.claude-work"))
        #expect(try await login(#"echo '{"authMethod":"none"}'; exit 1"#) == ClaudeLogin(isLoggedIn: false, email: nil))
        #expect(try await login("echo 'unknown command' >&2; exit 1") == nil)
        #expect(try await login("exec sleep 60", timeout: .milliseconds(200)) == nil)
    }
}

struct SettingsDatabaseTests {
    private func url(_ folder: TemporaryFolder) -> URL { folder.url.appendingPathComponent("Settings/VibeDiff.db") }

    @Test func keepsEveryKindOfValue() throws {
        let folder = try TemporaryFolder(), date = Date(timeIntervalSince1970: 1000)
        do {
            let database = try SettingsDatabase(at: url(folder))
            #expect(database.isNew && database.read("a") == nil)
            database.write(true, "a")
            database.write(12.5, "b")
            database.write("it's \u{0111}\u{1F600} <x>", "c")
            database.write([["folder", "name"]], "d")
            database.write([["path": "/x", "openedAt": date]], "e")
            database.write("old", "f")
            database.write("new", "f")
            database.write("gone", "g")
            database.write(nil, "g")
        }
        let database = try SettingsDatabase(at: url(folder))
        #expect(!database.isNew && database.read("a") as? Bool == true && database.read("b") as? Double == 12.5)
        #expect(database.read("c") as? String == "it's \u{0111}\u{1F600} <x>" && database.read("d") as? [[String]] == [["folder", "name"]])
        #expect((database.read("e") as? [[String: Any]])?.first?["openedAt"] as? Date == date)
        #expect(database.read("f") as? String == "new" && database.read("g") == nil)
    }

    @Test func aDamagedFileIsMovedAside() throws {
        let folder = try TemporaryFolder(), file = url(folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try String(repeating: "not a database ", count: 200).write(to: file, atomically: true, encoding: .utf8)
        let database = try SettingsDatabase(at: file)
        database.write(1, "a")
        #expect(database.isNew && database.read("a") as? Int == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).contains { $0.contains("damaged") })
    }

    @Test func aFolderThatCannotBeWrittenIsAnError() {
        #expect(throws: (any Error).self) { try SettingsDatabase(at: URL(fileURLWithPath: "/dev/null/VibeDiff.db")) }
    }

    @Test func manyWritesAreQuick() throws {
        let folder = try TemporaryFolder(), database = try SettingsDatabase(at: url(folder))
        let start = ContinuousClock.now
        for index in 0..<1000 { database.write(index, "frame") }
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
