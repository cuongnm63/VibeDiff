import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct LoginEnvironmentTests {
    @Test func parsesAfterTheMarker() {
        let output = Data(("motd\n" + LoginEnvironment.marker + "PATH=/a\0HOME=/h\0A=x=y\nz\0").utf8)
        #expect(LoginEnvironment.parse(output) == ["PATH": "/a", "HOME": "/h", "A": "x=y\nz"])
    }

    @Test func stopsAtTheEndMarker() {
        let output = Data((LoginEnvironment.marker + "PATH=/a\0" + LoginEnvironment.endMarker + "B=late\0").utf8)
        #expect(LoginEnvironment.parse(output) == ["PATH": "/a"])
    }

    @Test func noMarkerIsNil() {
        #expect(LoginEnvironment.parse(Data("PATH=/a\0HOME=/h\0".utf8)) == nil)
    }

    @Test func argumentsAreExact() {
        #expect(LoginEnvironment.arguments() == [
            "-l", "-i", "-c", "/usr/bin/printf '\\0VIBEDIFF-ENV\\0'; /usr/bin/env -0; /usr/bin/printf '\\0VIBEDIFF-END\\0'",
        ])
    }

    @Test func startsFromAMinimalBase() {
        let app = ["HOME": "/h", "USER": "u", "LOGNAME": "u", "SHELL": "/bin/zsh", "TMPDIR": "/t", "LANG": "en_US.UTF-8",
                   "__CF_USER_TEXT_ENCODING": "0x1F5:0:0", "SSH_AUTH_SOCK": "/s", "PATH": "/app/bin", "CLAUDECODE": "1",
                   "ANTHROPIC_BASE_URL": "http://localhost:1", "GIT_EDITOR": "true", "MCP_TIMEOUT": "1"]
        var expected = app.filter { ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "__CF_USER_TEXT_ENCODING", "SSH_AUTH_SOCK"].contains($0.key) }
        expected["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        #expect(LoginEnvironment.base(from: app) == expected)
        #expect(LoginEnvironment.base(from: [:]) == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    }

    @Test func loadsFromALoginShell() async throws {
        let folder = try TemporaryFolder()
        let environment = await LoginEnvironment.load(shell: "/bin/sh", fallback: ["HOME": folder.url.path])
        #expect(environment["PATH"]?.contains("/usr/bin") == true)
        #expect(environment["HOME"] == folder.url.path)
    }

    @Test func theProfileDecides() async throws {
        let folder = try TemporaryFolder()
        let shell = try folder.executable("profile-shell", "#!/bin/sh\nexport CLAUDE_CODE_USE_BEDROCK=1\nexec /bin/sh \"$@\"\n")
        let app = ["HOME": folder.url.path, "ONLY_IN_APP": "x", "CLAUDECODE": "1", "ANTHROPIC_BASE_URL": "http://localhost:1",
                   "PATH": "/app/bin:/usr/bin:/bin"]
        let environment = await LoginEnvironment.load(shell: shell.path, fallback: app)
        #expect(environment["CLAUDE_CODE_USE_BEDROCK"] == "1")
        #expect(environment["ONLY_IN_APP"] == nil)
        #expect(environment["CLAUDECODE"] == nil)
        #expect(environment["ANTHROPIC_BASE_URL"] == nil)
        #expect(environment["PATH"]?.contains("/app/bin") == false)
    }

    @Test func theFallbackHasNoNestingVariables() async {
        let app = ["PATH": "/fallback", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "ANTHROPIC_BASE_URL": "http://localhost:1"]
        let environment = await LoginEnvironment.load(shell: "/no/such/shell", fallback: app)
        #expect(environment == ["PATH": "/fallback", "ANTHROPIC_BASE_URL": "http://localhost:1"])
    }

    @Test func fallsBackAfterTheTimeout() async throws {
        let folder = try TemporaryFolder()
        let shell = try folder.executable("slow-shell", "#!/bin/sh\nsleep 10\n")
        let started = ContinuousClock.now
        let environment = await LoginEnvironment.load(shell: shell.path, fallback: ["PATH": "/fallback"], timeout: .milliseconds(500))
        #expect(environment == ["PATH": "/fallback"])
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    // Ignoring SIGTERM, the background process outlives the shell and keeps its output open.
    @Test func aBackgroundProcessDoesNotDelayTheResult() async throws {
        let folder = try TemporaryFolder()
        let pidFile = folder.url.appendingPathComponent("background.pid")
        let shell = try folder.executable("daemon-shell", "#!/bin/sh\ntrap '' TERM\nsleep 30 &\necho $! > '\(pidFile.path)'\nexec /bin/sh \"$@\"\n")
        let started = ContinuousClock.now
        let environment = await LoginEnvironment.load(shell: shell.path, fallback: ["HOME": folder.url.path, "MARK": "fallback"],
                                                      timeout: .seconds(10))
        if let text = try? String(contentsOf: pidFile, encoding: .utf8), let background = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            kill(background, SIGKILL)
        }
        #expect(environment["MARK"] == nil)
        #expect(environment["PATH"] != nil)
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func theTimeoutEndsTheWholeGroup() async throws {
        let folder = try TemporaryFolder()
        let pidFile = folder.url.appendingPathComponent("background.pid")
        let shell = try folder.executable("stuck-shell", "#!/bin/sh\ntrap '' TERM\nsleep 30 &\necho $! > '\(pidFile.path)'\nsleep 30\n")
        // Long enough for the shell to start and write the pid file on a busy machine.
        _ = await LoginEnvironment.load(shell: shell.path, fallback: [:], timeout: .seconds(3))
        let text = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let background = try #require(pid_t(text))
        #expect(await eventually { kill(background, 0) != 0 })
    }

    @Test func findsTheFirstExecutable() throws {
        let folder = try TemporaryFolder()
        let a = folder.url.appendingPathComponent("a"), b = folder.url.appendingPathComponent("b"), c = folder.url.appendingPathComponent("c")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try "plain".write(to: a.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: b.appendingPathComponent("claude"), withIntermediateDirectories: true)
        let claude = try folder.executable("c/claude")

        let found = LoginEnvironment.executable(named: "claude", path: [a.path, b.path, c.path].joined(separator: ":"))
        #expect(found?.path == claude.path)
        #expect(LoginEnvironment.executable(named: "claude", path: a.path) == nil)
        #expect(LoginEnvironment.executable(named: "claude", path: nil) == nil)
    }
}
