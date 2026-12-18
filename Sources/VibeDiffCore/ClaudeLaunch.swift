import Foundation

public enum ClaudeLaunchError: Error, Equatable, Sendable { case notFound }

/// Everything needed to start `claude` for one conversation in one folder.
public struct ClaudeLaunch: Equatable, Sendable {
    public enum Session: Equatable, Sendable { case new(id: String), resume(id: String), continueLast }

    public let executable: URL, folder: URL, environment: [String: String]
    public var session: Session

    public var arguments: [String] {
        let fixed = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                     "--permission-prompt-tool", "stdio", "--include-partial-messages"]
        switch session {
        case .new(let id): return fixed + ["--session-id", id]
        case .resume(let id): return fixed + ["--resume", id]
        case .continueLast: return fixed + ["--continue"]
        }
    }

    public var configDirectory: URL {
        if let directory = environment["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".claude", isDirectory: true)
    }

    /// environment: the login environment, passed on unchanged.
    /// claudePath: the ClaudePath user default; when set it is used instead of a PATH lookup, and must be executable.
    public static func prepare(folder: URL, session: Session, environment: [String: String],
                               claudePath: String? = nil) -> Result<ClaudeLaunch, ClaudeLaunchError> {
        let executable: URL?
        if var claudePath, !claudePath.isEmpty {
            if claudePath == "~" || claudePath.hasPrefix("~/") {
                claudePath = (environment["HOME"] ?? NSHomeDirectory()) + claudePath.dropFirst()
            }
            executable = LoginEnvironment.isExecutableFile(claudePath) ? URL(fileURLWithPath: claudePath) : nil
        } else {
            executable = LoginEnvironment.executable(named: "claude", path: environment["PATH"])
        }
        guard let executable else { return .failure(.notFound) }
        return .success(ClaudeLaunch(executable: executable, folder: folder, environment: environment, session: session))
    }
}
