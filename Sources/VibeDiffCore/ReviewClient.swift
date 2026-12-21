import Foundation

/// Where a project's pull requests are.
public enum ReviewService: String, CaseIterable, Sendable {
    case gitHub, gitLab, bitbucket

    public var name: String {
        switch self {
        case .gitHub: "GitHub"
        case .gitLab: "GitLab"
        case .bitbucket: "Bitbucket"
        }
    }

    /// What it calls a pull request.
    public var request: String { self == .gitLab ? "merge request" : "pull request" }
    public var sign: String { self == .gitLab ? "!" : "#" }
}

public enum ReviewProblem: Error, Equatable, Sendable {
    case notInstalled(ReviewService), notLoggedIn(ReviewService), offline(ReviewService), failed(String)

    public var text: String {
        switch self {
        case .notInstalled(.gitLab): "The GitLab CLI was not found. Install it with \u{201C}brew install glab\u{201D}, or check that your shell's PATH includes it."
        case .notInstalled: "The GitHub CLI was not found. Install it with \u{201C}brew install gh\u{201D}, or check that your shell's PATH includes it."
        case .notLoggedIn(.bitbucket): "VibeDiff has no valid token for Bitbucket."
        case .notLoggedIn(let service): "The \(service.name) CLI is not logged in."
        case .offline(let service): "\(service.name) cannot be reached."
        case .failed(let reason): reason
        }
    }

    public var needsLogin: Bool { if case .notLoggedIn = self { true } else { false } }
    /// Nothing changes until the user does something.
    public var needsUser: Bool { if case .notInstalled = self { true } else { needsLogin } }
}

/// What the app asks of GitHub, GitLab and Bitbucket. It is all done by another program; the app has no network code.
public protocol ReviewClient: Sendable {
    func inbox() async throws -> ReviewInbox
    func details(of id: PullRequestID) async throws -> PullRequestDetails
    /// What it changes, compared with where its branch began.
    func files(of pull: PullRequestDetails) async throws -> [PullRequestFile]
    func content(of path: String, at commit: String, in id: PullRequestID) async throws -> FileContent
    /// In the user's name. `commit` is the one they looked at.
    func send(_ answer: ReviewAnswer, _ body: String, to id: PullRequestID, commit: String) async throws
    /// On lines of the changes, at the commit that `pull` has.
    func comment(_ body: String, on place: CommentPlace, of pull: PullRequestDetails) async throws
    func reply(_ body: String, to thread: PullRequestThread, of id: PullRequestID) async throws
    /// Marks it as done, or opens it again.
    func resolve(_ thread: PullRequestThread, _ isResolved: Bool, of id: PullRequestID) async throws
    /// Who can be asked for a review there, also those who were.
    func candidates(for pull: PullRequestDetails) async throws -> [ReviewerCandidate]
    /// Besides those who were asked before.
    func request(_ people: [ReviewerCandidate], for pull: PullRequestDetails) async throws
    /// The commit that `pull` has, and no later one. What becomes of its branch is what the repository says.
    func merge(_ pull: PullRequestDetails, by method: MergeMethod) async throws
}

extension ReviewClient {
    /// One file of a pull request, read from the service: its commits need not be in the local repository, which stays as it is.
    public func load(_ file: ChangedFile) async throws -> LoadedFile {
        guard let revision = file.revision, let id = revision.pullRequest, let parent = revision.parent else { throw ReviewProblem.failed("This file belongs to no pull request.") }
        let empty = FileContent.text(TextLines(""))
        async let old = file.status == .added ? empty : content(of: file.oldPath ?? file.path, at: parent, in: id)
        async let new = file.status == .deleted ? empty : content(of: file.path, at: revision.commit, in: id)
        let (before, after) = try await (old, new)
        guard case .text(let oldLines) = before else { return .message(GitClient.message(for: before)) }
        guard case .text(let newLines) = after else { return .message(GitClient.message(for: after)) }
        let whole = FileDiff(old: oldLines, new: newLines, hunks: [Hunk(old: 0..<oldLines.count, new: 0..<newLines.count)].filter { !$0.old.isEmpty || !$0.new.isEmpty })
        guard file.status != .added, file.status != .deleted else { return .diff(whole) }
        let diff = FileDiff(old: oldLines, new: newLines, hunks: try await ReviewTool.hunks(oldLines, newLines))
        return .diff(diff.isConsistent ? diff : FileDiff(old: oldLines, new: newLines, hunks: diff.commonEnvelope()))
    }
}

/// The program that talks to a service.
struct ReviewTool: Sendable {
    let service: ReviewService
    let executable: URL
    let environment: [String: String]
    private static let timeout: Duration = .seconds(40)

    /// `arguments` gets the file with `input`: arguments can be read by every program on the machine. `secret` goes to the standard input for the same reason.
    /// `status` is nil when the output was longer than `limit`.
    func run(input: Data? = nil, secret: String? = nil, limit: Int = .max, _ arguments: (URL?) -> [String]) async throws -> (output: Data, status: Int32?, errors: String) {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = input.map { _ in folder.appendingPathComponent("input") }
        if let input, let file { try input.write(to: file) }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments(file)
        process.environment = environment
        // Not in the project, whose repository `gh` and `glab` would look at.
        process.currentDirectoryURL = folder
        let started = process
        return try await withThrowingTaskGroup(of: (Data, Int32?, String).self) { group in
            group.addTask {
                let (output, status, errors) = try await ProcessStream.run(started, into: Data(), launch: { process in
                    if let secret {
                        // Short enough for the buffer of a pipe, so nobody has to wait for a reader.
                        let pipe = Pipe.closedOnExec()
                        pipe.fileHandleForWriting.write(Data(secret.utf8))
                        try pipe.fileHandleForWriting.close()
                        process.standardInput = pipe
                    }
                    try process.run()
                }) { $0.append($1); return $0.count <= limit }
                return (output, status, String(decoding: errors, as: UTF8.self))
            }
            group.addTask { [service] in
                try await Task.sleep(for: Self.timeout)
                throw ReviewProblem.offline(service)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vibediff-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func problem(_ service: ReviewService, status: Int32, _ errors: String, prefix: String) -> ReviewProblem {
        if ["error connecting to", "dial tcp", "no such host", "i/o timeout", "TLS handshake", "connection reset", "EOF"].contains(where: errors.contains) { return .offline(service) }
        let lines = errors.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "ERROR" }
        let text = lines.map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 }.joined(separator: "\n")
        return .failed(text.isEmpty ? "The \(service.name) CLI stopped with exit code \(status)." : text)
    }

    /// A name goes into the path of a request, so it can be nothing but a name.
    static func parts(_ repository: String) throws -> [String] {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.allSatisfy { $0 == 0x2D || $0 == 0x2E || $0 == 0x5F || ($0 < 0x80 && Character(UnicodeScalar($0)).isLetter) || (0x30...0x39).contains($0) } })
        else { throw noRepository(repository) }
        return parts
    }

    static func noRepository(_ name: String) -> ReviewProblem { .failed("\u{201C}\(name)\u{201D} is no repository.") }

    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func escaped(_ text: some StringProtocol) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? String(text) }
    static func escaped(path: String) -> String { path.split(separator: "/").map { escaped($0) }.joined(separator: "/") }

    static func hunks(_ old: TextLines, _ new: TextLines) async throws -> [Hunk] {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(old.text.utf8).write(to: folder.appendingPathComponent("old"))
        try Data(new.text.utf8).write(to: folder.appendingPathComponent("new"))
        let process = GitClient.process(["diff", "--no-index", "-U0", "--inter-hunk-context=0", "--no-color", "--no-ext-diff", "--no-textconv", "--", "old", "new"], in: folder, environment: [:])
        let (output, status, errors) = try await ProcessStream.run(process, into: Data()) { $0.append($1); return true }
        guard let status, status <= 1 else { throw GitError(status: status ?? 1, errors: errors) }
        return FileDiff.parseHunks(output)
    }
}
