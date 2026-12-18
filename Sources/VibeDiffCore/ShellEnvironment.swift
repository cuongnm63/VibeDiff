import Foundation

public enum ShellEnvironment {
    public static func make(from base: [String: String]) -> [String: String] {
        var env = withoutNesting(base)
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    /// Without the variables Claude Code sets for its own children, which change how a nested `claude` behaves.
    public static func withoutNesting(_ base: [String: String]) -> [String: String] {
        base.filter { key, _ in key != "CLAUDECODE" && !key.hasPrefix("CLAUDE_CODE_") }
    }
}
