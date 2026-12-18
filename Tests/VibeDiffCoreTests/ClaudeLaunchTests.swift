import Foundation
import Testing
@testable import VibeDiffCore

struct ClaudeLaunchTests {
    private static let fixed = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                "--permission-prompt-tool", "stdio", "--include-partial-messages"]

    private func launch(_ session: ClaudeLaunch.Session = .new(id: "u"), environment: [String: String] = [:]) throws -> ClaudeLaunch {
        try ClaudeLaunch.prepare(folder: URL(fileURLWithPath: "/tmp"), session: session, environment: environment, claudePath: "/bin/sh").get()
    }

    @Test func argumentsAreExact() throws {
        #expect(try launch().arguments == Self.fixed + ["--session-id", "u"])
    }

    @Test func resumeAndContinue() throws {
        #expect(try launch(.resume(id: "x")).arguments == Self.fixed + ["--resume", "x"])
        #expect(try launch(.continueLast).arguments == Self.fixed + ["--continue"])
    }

    @Test func removesNestingVariables() throws {
        let environment = try launch(environment: [
            "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "ANTHROPIC_BASE_URL": "http://localhost:1", "CLAUDE_CONFIG_DIR": "/c",
            "PATH": "/usr/bin",
        ]).environment
        #expect(environment == ["ANTHROPIC_BASE_URL": "http://localhost:1", "CLAUDE_CONFIG_DIR": "/c", "PATH": "/usr/bin"])
    }

    @Test func notFoundWithoutClaude() throws {
        let folder = try TemporaryFolder()
        let result = ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: ["PATH": folder.url.path])
        #expect(result == .failure(.notFound))
    }

    @Test func findsClaudeOnThePath() throws {
        let folder = try TemporaryFolder()
        let claude = try FakeClaudeFile.make(in: folder.url)
        let launch = try ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: ["PATH": folder.url.path]).get()
        #expect(launch.executable.path == claude.path)
        #expect(launch.folder == folder.url)
    }

    @Test func claudePathWins() throws {
        let folder = try TemporaryFolder()
        let claude = try FakeClaudeFile.make(in: folder.url.appendingPathComponent("chosen"))
        let onPath = try FakeClaudeFile.make(in: folder.url.appendingPathComponent("path"))
        let environment = ["PATH": onPath.deletingLastPathComponent().path]

        let chosen = ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: environment, claudePath: claude.path)
        #expect(try chosen.get().executable.path == claude.path)

        let plain = folder.url.appendingPathComponent("plain")
        try "text".write(to: plain, atomically: true, encoding: .utf8)
        #expect(ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: environment, claudePath: plain.path) == .failure(.notFound))
    }

    @Test func configDirectory() throws {
        #expect(try launch(environment: ["CLAUDE_CONFIG_DIR": "/c", "HOME": "/h"]).configDirectory.path == "/c")
        #expect(try launch(environment: ["HOME": "/h"]).configDirectory.path == "/h/.claude")
    }
}

enum FakeClaudeFile {
    static func make(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("claude")
        try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }
}
