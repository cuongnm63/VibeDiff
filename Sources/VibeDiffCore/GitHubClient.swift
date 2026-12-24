import Foundation

/// Asks GitHub through `gh`, the user's GitHub CLI, which knows their login. The app never sees it.
public struct GitHubClient: ReviewClient {
    private let gh: ReviewTool
    private let repositories: [String]

    /// nil without `gh` on the PATH of `environment`, the login shell's.
    /// `repositories`: the only ones whose pull requests are listed; all if empty.
    public init?(repositories: [String] = [], environment: [String: String]) {
        guard let executable = LoginEnvironment.executable(named: "gh", path: environment["PATH"]) else { return nil }
        self.repositories = repositories
        // They change what is printed, or where it goes.
        var environment = environment.filter { !["GH_DEBUG", "GH_FORCE_TTY", "CLICOLOR_FORCE", "GH_REPO"].contains($0.key) }
        environment.merge(["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"]) { $1 }
        gh = ReviewTool(service: .gitHub, executable: executable, environment: environment)
    }

    // MARK: Reading

    public func inbox() async throws -> ReviewInbox {
        for name in repositories { _ = try ReviewTool.parts(name) }
        let (answer, warning) = try await ask(GitHubAnswer.Inbox.query(repositories), as: GitHubAnswer.Inbox.self)
        // A team can be asked for a pull request of the user's own.
        func rows(_ found: GitHubAnswer.Inbox.Found) -> [PullRequest] { found.nodes.compactMap { $0?.pullRequest } }
        let waiting = rows(answer.waiting).filter { $0.author != answer.viewer.login }
        return ReviewInbox(viewer: answer.viewer.login,
                           groups: [.waiting: waiting, .reviewing: rows(answer.reviewing), .own: rows(answer.own)], warning: warning)
    }

    public func details(of id: PullRequestID) async throws -> PullRequestDetails {
        let parts = try Self.parts(id.repository)
        let (answer, warning) = try await ask(GitHubAnswer.Details.query, ["owner": parts.owner, "name": parts.name, "number": id.number], as: GitHubAnswer.Details.self)
        guard let details = answer.repository?.details else { throw ReviewProblem.failed(warning ?? "This pull request cannot be read.") }
        return details
    }

    /// What it changes, compared with where its branch began.
    public func files(of pull: PullRequestDetails) async throws -> [PullRequestFile] {
        let path = try Self.path(pull.id.repository)
        async let listed = run(["api", "\(path)/pulls/\(pull.id.number)/files?per_page=100", "--paginate", "--jq",
                                ".[] | {filename, previous_filename, status, additions, deletions}"])
        async let base = run(["api", "\(path)/compare/\(pull.baseCommit)...\(pull.headCommit)?per_page=1", "--jq", ".merge_base_commit.sha"])
        let revision = FileRevision(commit: pull.headCommit, parent: String(decoding: try await base, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), pullRequest: pull.id)
        return try await listed.split(separator: UInt8(ascii: "\n")).map { line in
            let file = try JSONDecoder().decode(GitHubAnswer.File.self, from: line)
            let status: ChangedFile.Status = switch file.status {
            case "added", "copied": .added
            case "removed": .deleted
            case "renamed": .renamed
            default: .modified
            }
            return PullRequestFile(file: ChangedFile(path: file.filename, oldPath: status == .renamed ? file.previous_filename : nil, status: status, revision: revision),
                                   additions: file.additions, deletions: file.deletions)
        }
    }

    public func content(of path: String, at commit: String, in id: PullRequestID) async throws -> FileContent {
        let data = try await run(["api", "\(try Self.path(id.repository))/contents/\(ReviewTool.escaped(path: path))?ref=\(commit)", "-H", "Accept: application/vnd.github.raw+json"],
                                 limit: FileContent.sizeLimit)
        return FileContent.decode(data)
    }

    // MARK: Writing

    /// In the user's name. `commit` is the one they looked at: a push in the meantime is not approved along with it.
    public func send(_ answer: ReviewAnswer, _ body: String, to id: PullRequestID, commit: String) async throws {
        let path = try Self.path(id.repository)
        if answer == .comment { return try await post(["body": body], to: "\(path)/issues/\(id.number)/comments") }
        var fields: [String: any Sendable] = ["commit_id": commit, "event": answer == .approve ? "APPROVE" : "REQUEST_CHANGES"]
        if !body.isEmpty { fields["body"] = body }
        try await post(fields, to: "\(path)/pulls/\(id.number)/reviews")
    }

    public func comment(_ body: String, on place: CommentPlace, of pull: PullRequestDetails) async throws {
        let spot = place.spot, side = spot.isOld ? "LEFT" : "RIGHT"
        var fields: [String: any Sendable] = ["body": body, "commit_id": pull.headCommit, "path": spot.path, "line": spot.lines.upperBound, "side": side]
        if spot.lines.count > 1 { fields.merge(["start_line": spot.lines.lowerBound, "start_side": side]) { $1 } }
        try await post(fields, to: "\(try Self.path(pull.id.repository))/pulls/\(pull.id.number)/comments")
    }

    /// To the first comment; GitHub takes no answers to answers.
    public func reply(_ body: String, to thread: PullRequestThread, of id: PullRequestID) async throws {
        try await post(["body": body], to: "\(try Self.path(id.repository))/pulls/\(id.number)/comments/\(thread.comments[0].id)/replies")
    }

    public func resolve(_ thread: PullRequestThread, _ isResolved: Bool, of id: PullRequestID) async throws {
        let (answer, warning) = try await ask(GitHubAnswer.Resolve.query(isResolved), ["id": thread.id], as: GitHubAnswer.Resolve.self)
        guard answer.sent?.thread?.isResolved == isResolved else { throw ReviewProblem.failed(warning ?? "GitHub did not change the thread.") }
    }

    /// The teams of the repository first, then those who can be assigned: the list of collaborators is only for who can push.
    public func candidates(for pull: PullRequestDetails) async throws -> [ReviewerCandidate] {
        let path = try Self.path(pull.id.repository)
        async let people = run(["api", "\(path)/assignees?per_page=100", "--paginate", "--jq", ".[].login"])
        // A repository of a person has no teams, and an organization may not show them: then there are only people.
        async let teams = try? teams(of: pull.id.repository)
        let found = try await people
        return (await teams ?? []).map { ReviewerCandidate(name: $0.slug, detail: $0.name.lowercased() == $0.slug ? "Team" : $0.name, key: $0.slug, isTeam: true) }
            + String(decoding: found, as: UTF8.self).split(separator: "\n").map { ReviewerCandidate(name: String($0)) }
    }

    /// Those of the organization that have the repository. Its own list of teams is only for who administers it.
    private func teams(of repository: String) async throws -> [GitHubAnswer.Team] {
        let (owner, name) = try Self.parts(repository)
        var found: [GitHubAnswer.Team] = [], next: String?
        repeat {
            var variables: [String: any Sendable] = ["owner": owner, "name": name]
            if let next { variables["after"] = next }
            let (answer, _) = try await ask(GitHubAnswer.Teams.query, variables, as: GitHubAnswer.Teams.self)
            guard let page = answer.organization?.teams else { break }
            found += page.nodes.filter { $0.repositories.nodes.contains { $0.nameWithOwner.caseInsensitiveCompare(repository) == .orderedSame } }
            next = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : nil
        } while next != nil && found.count < 500
        return found
    }

    /// People by their login, teams by their slug.
    public func request(_ people: [ReviewerCandidate], for pull: PullRequestDetails) async throws {
        var fields: [String: any Sendable] = [:]
        let persons = people.filter { !$0.isTeam }.map(\.key), teams = people.filter(\.isTeam).map(\.key)
        if !persons.isEmpty { fields["reviewers"] = persons }
        if !teams.isEmpty { fields["team_reviewers"] = teams }
        try await post(fields, to: "\(try Self.path(pull.id.repository))/pulls/\(pull.id.number)/requested_reviewers")
    }

    public func merge(_ pull: PullRequestDetails, by method: MergeMethod) async throws {
        let name = switch method {
        case .squash, .squashFastForward: "squash"
        case .rebaseFastForward, .rebaseMerge, .fastForward: "rebase"
        case .merge: "merge"
        }
        try await post(["merge_method": name, "sha": pull.headCommit], to: "\(try Self.path(pull.id.repository))/pulls/\(pull.id.number)/merge", method: "PUT")
    }

    private func post(_ fields: [String: any Sendable], to path: String, method: String = "POST") async throws {
        _ = try await run(["api", path, "--method", method], input: JSONSerialization.data(withJSONObject: fields))
    }

    // MARK: Running gh

    private static func parts(_ repository: String) throws -> (owner: String, name: String) {
        let parts = try ReviewTool.parts(repository)
        guard parts.count == 2 else { throw ReviewTool.noRepository(repository) }
        return (parts[0], parts[1])
    }

    private static func path(_ repository: String) throws -> String {
        let (owner, name) = try parts(repository)
        return "repos/\(owner)/\(name)"
    }

    /// An organization can keep some of it back: then there are both an answer and an error.
    private func ask<T: Decodable>(_ query: String, _ variables: [String: any Sendable] = [:], as type: T.Type) async throws -> (T, warning: String?) {
        let input = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let output = try await run(["api", "graphql"], input: input, accepts: { (try? decoder.decode(GitHubAnswer.Envelope<T>.self, from: $0))?.data != nil })
        do {
            let answer = try decoder.decode(GitHubAnswer.Envelope<T>.self, from: output)
            let message = answer.errors?.first?.message
            guard let data = answer.data else { throw ReviewProblem.failed(message ?? "GitHub gave no answer.") }
            return (data, message)
        } catch let error as DecodingError {
            throw ReviewProblem.failed("GitHub gave an answer that VibeDiff cannot read. (\(error))")
        }
    }

    private func run(_ arguments: [String], input: Data? = nil, limit: Int = .max, accepts: @escaping @Sendable (Data) -> Bool = { _ in false }) async throws -> Data {
        let (output, status, errors) = try await gh.run(input: input, limit: limit) { input in arguments + (input.map { ["--input", $0.path] } ?? []) }
        if status == 0 || status == nil || accepts(output) { return output }
        throw Self.problem(status: status ?? 1, errors)
    }

    static func problem(status: Int32, _ errors: String) -> ReviewProblem {
        if status == 4 || errors.contains("HTTP 401") { return .notLoggedIn(.gitHub) }
        return ReviewTool.problem(.gitHub, status: status, errors, prefix: "gh: ")
    }
}
