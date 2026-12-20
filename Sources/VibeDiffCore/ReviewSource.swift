import Foundation

/// A service, the server it runs on, and where Bitbucket is asked.
public struct ReviewSource: Hashable, Sendable {
    public let service: ReviewService
    public let host: String
    /// Only for Bitbucket, which has no list across repositories.
    public let repositories: [String]

    public static let gitHub = ReviewSource(service: .gitHub, host: "github.com")

    public init(service: ReviewService, host: String, repositories: [String] = []) {
        self.service = service
        self.host = host
        self.repositories = repositories
    }
}

extension ReviewSource {
    /// Where a browser shows it.
    public func page(of id: PullRequestID) -> URL? {
        switch service {
        case .gitHub: URL(string: "https://\(host)/\(id.repository)/pull/\(id.number)")
        case .gitLab: URL(string: "https://\(host)/\(id.repository)/-/merge_requests/\(id.number)")
        case .bitbucket: URL(string: "https://\(host)/\(id.repository)/pull-requests/\(id.number)")
        }
    }
}

/// What the remotes of a repository say.
public struct ProjectSource: Equatable, Sendable {
    public let source: ReviewSource
    /// Its own there, `owner/name`.
    public let repositories: [String]
}

struct RemoteAddress: Equatable, Sendable {
    let host, path: String
    let isSSH: Bool

    /// `git@host:owner/name.git` or `https://host/owner/name`
    init?(_ text: some StringProtocol) {
        let text = String(text)
        if let match = text.wholeMatch(of: /(ssh|https?|git):\/\/(?:[^@\/]*@)?([A-Za-z0-9][A-Za-z0-9.-]*)(?::\d+)?\/+(.+)/) {
            (host, path, isSSH) = (match.2.lowercased(), Self.name(match.3), match.1 == "ssh")
        } else if let match = text.wholeMatch(of: /(?:[^@\/:\s]+@)?([A-Za-z0-9][A-Za-z0-9.-]*):(?!\/\/)(.+)/) {
            (host, path, isSSH) = (match.1.lowercased(), Self.name(match.2), true)
        } else {
            return nil
        }
    }

    private static func name(_ text: Substring) -> String {
        let text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return text.hasSuffix(".git") ? String(text.dropLast(4)) : text
    }
}

extension ReviewSource {
    /// Also a name that the SSH settings give the same server, such as `github.com-work`.
    private static func known(_ host: String) -> (ReviewService, String)? {
        for (service, name) in [(ReviewService.gitHub, "github.com"), (.gitLab, "gitlab.com"), (.bitbucket, "bitbucket.org")]
        where [name, "www." + name, "ssh." + name, "altssh." + name].contains(host) || host.hasPrefix(name + "-") { return (service, name) }
        return nil
    }

    /// `environment`: the login shell's. Only programs on this Mac are asked, no server.
    static func find(_ address: RemoteAddress, environment: [String: String]) async -> (ReviewService, String)? {
        if let known = known(address.host) { return known }
        var host = address.host
        if address.isSSH, let name = await sshHost(host, environment) {
            if let known = known(name) { return known }
            host = name
        }
        // A server of one's own can have any name; `glab` knows those with a login.
        if host.contains("."), host.split(separator: ".").contains(where: { $0.contains("gitlab") }) { return (.gitLab, host) }
        guard let glab = LoginEnvironment.executable(named: "glab", path: environment["PATH"]) else { return nil }
        let tool = ReviewTool(service: .gitLab, executable: glab, environment: environment.merging(["GLAB_CHECK_UPDATE": "false", "GLAB_SEND_TELEMETRY": "false", "NO_PROMPT": "true"]) { $1 })
        guard let (output, status, _) = try? await tool.run({ _ in ["config", "get", "user", "--host", host] }), status == 0,
              !String(decoding: output, as: UTF8.self).allSatisfy(\.isWhitespace) else { return nil }
        return (.gitLab, host)
    }

    /// The real name behind one from the SSH settings. `-G` only prints the settings and connects to nothing.
    private static func sshHost(_ host: String, _ environment: [String: String]) async -> String? {
        let tool = ReviewTool(service: .gitLab, executable: URL(fileURLWithPath: "/usr/bin/ssh"), environment: environment)
        guard let (output, status, _) = try? await tool.run({ _ in ["-G", host] }), status == 0 else { return nil }
        let name = String(decoding: output, as: UTF8.self).split(separator: "\n").first { $0.hasPrefix("hostname ") }?.dropFirst(9)
        // It becomes part of a command.
        return name.map(String.init).flatMap { $0.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9.-]*/) != nil ? $0.lowercased() : nil }
    }
}

extension GitClient {
    /// Where the pull requests of this repository are: at `origin`, or at the first other remote whose server is known. nil: nowhere.
    public func reviewSource(environment: [String: String]) async throws -> ProjectSource? {
        let output = Self.text(try await run(["remote", "-v"]))
        var remotes: [(name: Substring, address: RemoteAddress)] = []
        for line in output.split(separator: "\n") where line.hasSuffix("(fetch)") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 3, let address = RemoteAddress(parts[1]) { remotes.append((parts[0], address)) }
        }
        remotes = remotes.filter { $0.name == "origin" } + remotes.filter { $0.name != "origin" }
        var found: (service: ReviewService, host: String)?, repositories: [String] = []
        for (_, address) in remotes {
            guard let place = await ReviewSource.find(address, environment: environment), (try? ReviewTool.parts(address.path)) != nil else { continue }
            if found == nil { found = place }
            if let found, found == place, !repositories.contains(address.path) { repositories.append(address.path) }
        }
        return found.map { ProjectSource(source: ReviewSource(service: $0.service, host: $0.host, repositories: $0.service == .bitbucket ? repositories : []), repositories: repositories) }
    }
}
