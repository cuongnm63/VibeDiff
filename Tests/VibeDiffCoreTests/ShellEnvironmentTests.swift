import Testing
@testable import VibeDiffCore

struct ShellEnvironmentTests {
    @Test func setsTerminalVariables() {
        let env = ShellEnvironment.make(from: ["TERM": "dumb"])
        #expect(env["TERM"] == "xterm-256color")
        #expect(env["COLORTERM"] == "truecolor")
    }

    @Test func defaultsLangOnlyWhenMissing() {
        #expect(ShellEnvironment.make(from: [:])["LANG"] == "en_US.UTF-8")
        #expect(ShellEnvironment.make(from: ["LANG": "vi_VN.UTF-8"])["LANG"] == "vi_VN.UTF-8")
    }

    @Test func removesClaudeCodeVariables() {
        let env = ShellEnvironment.make(from: [
            "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SSE_PORT": "1",
        ])
        #expect(env.keys.allSatisfy { $0 != "CLAUDECODE" && !$0.hasPrefix("CLAUDE_CODE_") })
    }

    @Test func keepsOtherVariables() {
        let env = ShellEnvironment.make(from: ["PATH": "/usr/bin", "HOME": "/Users/x", "CLAUDE_CONFIG_DIR": "/c"])
        #expect(env["PATH"] == "/usr/bin")
        #expect(env["HOME"] == "/Users/x")
        #expect(env["CLAUDE_CONFIG_DIR"] == "/c")
    }
}
