import Foundation

public enum ClaudeLaunchError: Error, Equatable, Sendable { case notFound }

/// Everything needed to start `claude` in its own terminal window, in one folder.
public struct ClaudeLaunch: Equatable, Sendable {
    public enum Session: Equatable, Sendable { case new, continueLast }
    public typealias Launcher = @MainActor (ClaudeLaunch.Session) async -> Result<ClaudeLaunch, ClaudeLaunchError>

    public let executable: URL, folder: URL, environment: [String: String]
    public var session: Session

    public var arguments: [String] {
        switch session {
        case .new: []
        case .continueLast: ["--continue"]
        }
    }

    /// Login environment (cached per app run, loaded again after a .notFound), repository root from GitClient, else folder,
    /// and the ClaudePath user default.
    public static func live(folder: URL) -> Launcher {
        { session in
            let root = (try? await GitClient.open(folder))?.layout.root ?? folder
            let environment = await LoginEnvironmentCache.environment()
            let result = ClaudeLaunch.prepare(folder: root, session: session, environment: environment,
                                              claudePath: UserDefaults.standard.string(forKey: "ClaudePath"))
            if case .failure(.notFound) = result { LoginEnvironmentCache.forget() }
            return result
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
