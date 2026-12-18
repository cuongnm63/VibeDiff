import Foundation
import Testing
import VibeDiffTestSupport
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

    // The login environment has no nesting variables; the user's own CLAUDE_CODE_* settings must arrive.
    @Test func passesTheEnvironmentUnchanged() throws {
        let given = ["CLAUDE_CODE_USE_BEDROCK": "1", "ANTHROPIC_BASE_URL": "http://localhost:1", "CLAUDE_CONFIG_DIR": "/c", "PATH": "/usr/bin"]
        #expect(try launch(environment: given).environment == given)
    }

    @Test func notFoundWithoutClaude() throws {
        let folder = try TemporaryFolder()
        let result = ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: ["PATH": folder.url.path])
        #expect(result == .failure(.notFound))
    }

    @Test func findsClaudeOnThePath() throws {
        let folder = try TemporaryFolder()
        let claude = try folder.executable("claude")
        let launch = try ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: ["PATH": folder.url.path]).get()
        #expect(launch.executable.path == claude.path)
        #expect(launch.folder == folder.url)
    }

    @Test func claudePathWins() throws {
        let folder = try TemporaryFolder()
        let claude = try folder.executable("chosen/claude")
        let onPath = try folder.executable("path/claude")
        let environment = ["PATH": onPath.deletingLastPathComponent().path]

        let chosen = ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: environment, claudePath: claude.path)
        #expect(try chosen.get().executable.path == claude.path)

        let plain = folder.url.appendingPathComponent("plain")
        try "text".write(to: plain, atomically: true, encoding: .utf8)
        #expect(ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: environment, claudePath: plain.path) == .failure(.notFound))
    }

    @Test func claudePathExpandsATilde() throws {
        let folder = try TemporaryFolder()
        let claude = try folder.executable("tools/claude")
        let launch = ClaudeLaunch.prepare(folder: folder.url, session: .continueLast, environment: ["HOME": folder.url.path],
                                          claudePath: "~/tools/claude")
        #expect(try launch.get().executable.path == claude.path)
    }

    @Test func configDirectory() throws {
        #expect(try launch(environment: ["CLAUDE_CONFIG_DIR": "/c", "HOME": "/h"]).configDirectory.path == "/c")
        #expect(try launch(environment: ["HOME": "/h"]).configDirectory.path == "/h/.claude")
    }
}
