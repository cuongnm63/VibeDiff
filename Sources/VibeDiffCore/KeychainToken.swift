import Foundation

/// A token in the login keychain, through macOS's `security`: an entry that the app made itself would ask for the password after every build of it.
public actor KeychainToken {
    private let name: String
    private let keychain: String?
    private var known: String??

    /// `keychain`: another file than the login keychain.
    public init(name: String, keychain: String? = nil) {
        self.name = name
        self.keychain = keychain
    }

    /// nil when there is none.
    public func read() async -> String? {
        if let known { return known }
        let arguments = ["find-generic-password", "-s", name, "-a", "token", "-w"] + (keychain.map { [$0] } ?? [])
        guard let (output, status, _) = try? await Self.tool.run({ _ in arguments }) else { return nil }
        let token = status == 0 ? String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
        // 44 says that there is none; after another failure, such as a locked keychain, it is worth asking again.
        if status == 0 || status == 44 { known = .some(token) }
        return token
    }

    public func write(_ token: String) async throws {
        guard BitbucketClient.isToken(token) else { throw ReviewProblem.failed("This is no token.") }
        // Through the standard input, because every program can read arguments.
        let line = "add-generic-password -U -s \"\(name)\" -a token -w \"\(token)\"" + (keychain.map { " \"\($0)\"" } ?? "") + "\n"
        let (_, status, errors) = try await Self.tool.run(secret: line) { _ in ["-i"] }
        known = nil
        guard status == 0, errors.isEmpty, await read() == token else { throw ReviewProblem.failed("The token could not be saved in the keychain. \(errors)") }
    }

    public func remove() async {
        let arguments = ["delete-generic-password", "-s", name, "-a", "token"] + (keychain.map { [$0] } ?? [])
        _ = try? await Self.tool.run { _ in arguments }
        known = nil
    }

    private static let tool = ReviewTool(service: .bitbucket, executable: URL(fileURLWithPath: "/usr/bin/security"), environment: ProcessInfo.processInfo.environment)
}
