import Foundation

/// A login of Claude Code, kept apart by a config folder of its own. The app never sees the login itself:
/// Claude Code keeps it in the keychain, one for each folder.
public struct ClaudeAccount: Equatable, Sendable {
    public let id: String
    public var name: String
    /// What `CLAUDE_CONFIG_DIR` is set to.
    public let folder: String

    public init(id: String, name: String, folder: String) {
        self.id = id
        self.name = name
        self.folder = folder
    }

    /// Other ways to log in, which Claude Code prefers to the account's own, and where they are sent.
    private static let otherLogins: Set<String> = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_PROFILE", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN",
        "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
    ]

    public func environment(from shell: [String: String]) -> [String: String] {
        var environment = shell.filter { !Self.otherLogins.contains($0.key) }
        environment["CLAUDE_CONFIG_DIR"] = folder
        return environment
    }

    /// `~/.claude-work` for "Work", as Claude Code's documentation names them.
    public static func folder(named name: String, home: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).replacingOccurrences(of: "\u{0111}", with: "d")
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return home + "/.claude-" + (words.isEmpty ? "account" : words.joined(separator: "-"))
    }
}

extension ClaudeAccount {
    /// The names of the skills and commands in a config folder; nothing in them is read.
    public static func skills(in folder: String) -> Set<String> {
        let manager = FileManager.default
        let skills = ((try? manager.contentsOfDirectory(atPath: folder + "/skills")) ?? []).filter { manager.fileExists(atPath: "\(folder)/skills/\($0)/SKILL.md") }
        let commands = ((try? manager.contentsOfDirectory(atPath: folder + "/commands")) ?? []).filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }
        return Set(skills + commands)
    }
}

/// What `claude auth status` says.
public struct ClaudeLogin: Equatable, Sendable {
    public let isLoggedIn: Bool
    /// Not in Claude Code's documentation, so it may be missing.
    public let email: String?
}

extension ClaudeLaunch {
    /// The same start with another login; nil leaves everything as the shell has it.
    public func using(_ account: ClaudeAccount?) -> ClaudeLaunch {
        guard let account else { return self }
        return ClaudeLaunch(executable: executable, folder: folder, environment: account.environment(from: environment), session: session)
    }

    /// nil when Claude Code does not answer.
    public func login(timeout: Duration = .seconds(15)) async -> ClaudeLogin? {
        guard let (output, status) = await answer(to: ["auth", "status"], in: folder, timeout: timeout),
              let answer = try? JSONDecoder().decode(JSONValue.self, from: output), case .object = answer else { return nil }
        return ClaudeLogin(isLoggedIn: status == 0, email: answer["email"]?.stringValue)
    }

    private func answer(to arguments: [String], in folder: URL, timeout: Duration) async -> (output: Data, status: Int32)? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = environment
        let run = Task {
            try await ProcessStream.run(process, into: Data()) { output, piece in
                output.append(piece)
                return output.count < 2_000_000
            }
        }
        let clock = Task {
            try await Task.sleep(for: timeout)
            run.cancel()
        }
        defer { clock.cancel() }
        guard let result = try? await run.value, let status = result.status else { return nil }
        return (result.state, status)
    }

    /// Of the native installation, whose command is a link to `…/versions/2.1.352`; nothing is started for it.
    public var installedVersion: String? {
        let name = executable.resolvingSymlinksInPath().lastPathComponent
        return name.wholeMatch(of: /\d+\.\d+\.\d+/) != nil ? name : nil
    }

    public var updateCommand: String { "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "' update" }

    /// Types nothing secret: Claude Code opens the browser, and the user logs in there.
    public var loginCommand: String {
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // The terminal may have the folder of another account.
        let folder = environment["CLAUDE_CONFIG_DIR"].map { "CLAUDE_CONFIG_DIR=" + quoted($0) } ?? "-u CLAUDE_CONFIG_DIR"
        return "env \(folder) \(quoted(executable.path)) auth login"
    }
}
