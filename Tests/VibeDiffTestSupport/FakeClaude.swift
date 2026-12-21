import Foundation

/// A stand-in for Claude Code's terminal window: it names the conversation in the terminal's title, turns on bracketed
/// paste as Claude Code does, and keeps its arguments, its config folder and what it was given in its folder.
public struct FakeClaude {
    public var title: String
    public var greeting: String
    /// Ends by itself after its greeting, with this code.
    public var exitCode: Int32?

    public init(title: String = "\u{2733} Fix the coupon", greeting: String = "Claude Code (stand-in)", exitCode: Int32? = nil) {
        self.title = title
        self.greeting = greeting
        self.exitCode = exitCode
    }

    public func install(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        try text(for: folder).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    public static func arguments(in folder: URL) -> [String]? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("argv"), encoding: .utf8) else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    /// `CLAUDE_CONFIG_DIR` as it started; empty when it was not set.
    public static func configFolder(in folder: URL) -> String? {
        (try? String(contentsOf: folder.appendingPathComponent("config"), encoding: .utf8))?.trimmingCharacters(in: .newlines)
    }

    /// Everything typed or pasted, with the bracketed paste marks.
    public static func input(in folder: URL) -> String {
        (try? String(contentsOf: folder.appendingPathComponent("input"), encoding: .utf8)) ?? ""
    }

    private func text(for folder: URL) -> String {
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let end = exitCode.map { "exit \($0)" } ?? "stty -icanon -echo 2>/dev/null\nexec cat >> \"$here/input\""
        return """
        #!/bin/sh
        here=\(quoted(folder.path))
        : > "$here/argv"
        for argument in "$@"; do printf '%s\\n' "$argument" >> "$here/argv"; done
        printf '%s\\n' "$CLAUDE_CONFIG_DIR" > "$here/config"
        printf '\\033]0;%s\\007' \(quoted(title))
        printf '\\033[?2004h'
        printf '%s\\r\\n' \(quoted(greeting))
        \(end)
        """
    }
}
