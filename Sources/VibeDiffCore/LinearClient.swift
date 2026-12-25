import Foundation

/// Asks Linear with macOS's own `curl` and an API key that the user made for VibeDiff.
public struct LinearClient: Sendable {
    private static let address = "https://api.linear.app/graphql"
    private let key: String
    private let curl: ReviewTool

    public init(key: String, environment: [String: String], executable: URL = URL(fileURLWithPath: "/usr/bin/curl")) {
        self.key = key
        curl = ReviewTool(service: .bitbucket, executable: executable, environment: environment)
    }

    // MARK: Reading

    private static let state = "id name color type position"
    private static let row = "id identifier title url branchName priority updatedAt state { \(state) } project { id name } parent { id identifier title } labels(first: 10) { nodes { name color } }"

    /// Whose key it is. Throws if it is not valid.
    public func viewer() async throws -> String { try await ask("query { viewer { displayName } }", as: Viewer.self).viewer.displayName }

    public func inbox() async throws -> LinearInbox {
        try await ask("""
        query { organization { name } teams(first: 100) { nodes { key } } viewer { displayName
          assignedIssues(first: 100, orderBy: updatedAt, filter: { state: { type: { nin: ["completed", "canceled", "duplicate"] } } }) { nodes { \(Self.row) } } } }
        """, as: Inbox.self).inbox
    }

    /// Those that are not finished, by name.
    public func projects() async throws -> [LinearProject] {
        try await ask("query { projects(first: 250, orderBy: updatedAt, filter: { status: { type: { nin: [\"completed\", \"canceled\"] } } }) { nodes { id name } } }", as: Projects.self)
            .projects.nodes.map(\.project).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// `id`: also its number, such as `TEA-12`.
    public func details(of id: String) async throws -> LinearDetails {
        try await ask("""
        query($id: String!) { issue(id: $id) { \(Self.row) description createdAt dueDate estimate assignee { displayName } creator { displayName }
          team { name states(first: 50) { nodes { \(Self.state) } } } attachments(first: 20) { nodes { title url } }
          children(first: 50) { nodes { \(Self.row) subIssueSortOrder assignee { displayName } } }
          comments(first: 100) { nodes { id body createdAt resolvedAt parent { id } user { displayName } externalUser { displayName } botActor { name } } } } }
        """, ["id": id], as: Whole.self).issue.details
    }

    // MARK: Changing, in the user's name

    public func setState(_ state: LinearState, of issue: LinearIssue) async throws {
        try await change("mutation($id: String!, $state: String!) { done: issueUpdate(id: $id, input: { stateId: $state }) { success } }", ["id": issue.id, "state": state.id])
    }

    public func comment(_ body: String, on issue: LinearIssue) async throws {
        try await change("mutation($input: CommentCreateInput!) { done: commentCreate(input: $input) { success } }", ["input": ["issueId": issue.id, "body": body]])
    }

    private func change(_ query: String, _ variables: [String: any Sendable]) async throws {
        guard try await ask(query, variables, as: Done.self).done.success else { throw LinearProblem.failed("Linear did not take it.") }
    }

    // MARK: Running curl

    private func ask<T: Decodable>(_ query: String, _ variables: [String: any Sendable] = [:], as type: T.Type) async throws -> T {
        // It is written into a line of curl's settings.
        guard BitbucketClient.isToken(key) else { throw LinearProblem.notLoggedIn }
        let input = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables], options: .sortedKeys)
        let answer: (output: Data, status: Int32?, errors: String)
        do {
            answer = try await curl.run(input: input, secret: "header = \"Authorization: \(key)\"\n") { file in
                // The user's .curlrc could print more, or send it elsewhere. Without --location the key goes to no other host.
                ["--disable", "--silent", "--show-error", "--proto", "=https", "--max-time", "35", "--config", "-", "--write-out", "%{stderr}\\n%{http_code}",
                 "--header", "Content-Type: application/json", "--data-binary", "@\(file!.path)", Self.address]
            }
        } catch is ReviewProblem { throw LinearProblem.offline }
        guard answer.status == 0 else { throw LinearProblem.offline }
        let code = answer.errors.split(separator: "\n").last.flatMap { Int($0) } ?? 0
        // An answer can have errors with status 200 as well.
        if let problem = Self.problem(code, answer.output) { throw problem }
        do { return try BitbucketAnswer.decoder.decode(Answer<T>.self, from: answer.output).data } catch {
            throw LinearProblem.failed("Linear gave an answer that VibeDiff cannot read. (\(error))")
        }
    }

    static func problem(_ code: Int, _ output: Data) -> LinearProblem? {
        let errors = (try? JSONDecoder().decode(Failure.self, from: output))?.errors ?? [], reason = errors.first
        if code == 401 || errors.contains(where: { $0.extensions?.code == "AUTHENTICATION_ERROR" }) { return .notLoggedIn }
        if code == 429 || errors.contains(where: { $0.extensions?.code == "RATELIMITED" }) { return .failed("Linear takes no more requests for now. It allows a certain number per hour.") }
        if let reason { return .failed(reason.extensions?.userPresentableMessage ?? reason.message) }
        return (200..<300).contains(code) ? nil : .failed("Linear answered with HTTP \(code).")
    }

    // MARK: What Linear answers

    private struct Failure: Decodable {
        struct Reason: Decodable {
            struct More: Decodable { let code, userPresentableMessage: String? }
            let message: String
            let extensions: More?
        }
        let errors: [Reason]?
    }

    private struct Answer<T: Decodable>: Decodable { let data: T }
    private struct Page<T: Decodable>: Decodable { let nodes: [T] }
    private struct Name: Decodable { let name: String }
    private struct Person: Decodable { let displayName: String }
    private struct Viewer: Decodable { let viewer: Person }
    private struct Done: Decodable {
        struct Result: Decodable { let success: Bool }
        let done: Result
    }

    private struct State: Decodable {
        let id, name, color, type: String
        let position: Double
        var state: LinearState { LinearState(id: id, name: name, color: color, kind: .init(rawValue: type) ?? .backlog, position: position) }
    }

    private struct Row: Decodable {
        struct Label: Decodable { let name, color: String }
        struct Parent: Decodable { let id, identifier, title: String }
        let id, identifier, title, branchName: String
        let url: URL
        let priority: Double
        let updatedAt: Date
        let state: State
        let project: Project?
        let labels: Page<Label>
        let parent: Parent?
        /// Only asked for with the parts of an issue.
        let subIssueSortOrder: Double?
        let assignee: Person?

        var issue: LinearIssue {
            LinearIssue(id: id, number: identifier, title: title, url: url, branch: branchName, state: state.state, priority: Int(priority), labels: labels.nodes.map { .init(name: $0.name, color: $0.color) },
                        project: project?.project, updated: updatedAt, parent: parent.map { .init(id: $0.id, number: $0.identifier, title: $0.title) }, assignee: assignee?.displayName)
        }
    }

    private struct Project: Decodable {
        let id, name: String
        var project: LinearProject { .init(id: id, name: name) }
    }

    private struct Projects: Decodable { let projects: Page<Project> }

    private struct Inbox: Decodable {
        struct Team: Decodable { let key: String }
        struct Viewer: Decodable { let displayName: String; let assignedIssues: Page<Row> }
        let organization: Name
        let teams: Page<Team>
        let viewer: Viewer
        var inbox: LinearInbox { .init(viewer: viewer.displayName, workspace: organization.name, teams: Set(teams.nodes.map(\.key)), issues: viewer.assignedIssues.nodes.map(\.issue)) }
    }

    private struct Whole: Decodable {
        struct Issue: Decodable {
            struct Team: Decodable { let name: String; let states: Page<State> }
            struct Attachment: Decodable { let title, url: String }
            struct Bot: Decodable { let name: String? }
            struct Parent: Decodable { let id: String }
            struct Comment: Decodable {
                let id, body: String
                let createdAt: Date
                let resolvedAt: Date?
                let parent: Parent?
                let user, externalUser: Person?
                let botActor: Bot?
            }

            let row: Row
            let description, dueDate: String?
            let createdAt: Date
            let estimate: Double?
            let assignee, creator: Person?
            let team: Team
            let attachments: Page<Attachment>
            let comments: Page<Comment>
            let children: Page<Row>

            private enum CodingKeys: CodingKey { case description, dueDate, createdAt, estimate, assignee, creator, team, attachments, comments, children }

            init(from decoder: any Decoder) throws {
                row = try Row(from: decoder)
                let values = try decoder.container(keyedBy: CodingKeys.self)
                description = try values.decodeIfPresent(String.self, forKey: .description)
                dueDate = try values.decodeIfPresent(String.self, forKey: .dueDate)
                createdAt = try values.decode(Date.self, forKey: .createdAt)
                estimate = try values.decodeIfPresent(Double.self, forKey: .estimate)
                assignee = try values.decodeIfPresent(Person.self, forKey: .assignee)
                creator = try values.decodeIfPresent(Person.self, forKey: .creator)
                team = try values.decode(Team.self, forKey: .team)
                attachments = try values.decode(Page<Attachment>.self, forKey: .attachments)
                comments = try values.decode(Page<Comment>.self, forKey: .comments)
                children = try values.decode(Page<Row>.self, forKey: .children)
            }

            var details: LinearDetails {
                let said = comments.nodes.map { comment in
                    LinearComment(id: comment.id, author: comment.user?.displayName ?? comment.externalUser?.displayName ?? comment.botActor?.name ?? "someone", date: comment.createdAt,
                                  body: comment.body, parent: comment.parent?.id, isResolved: comment.resolvedAt != nil)
                }
                return LinearDetails(issue: row.issue, body: description ?? "", team: team.name, assignee: assignee?.displayName, creator: creator?.displayName, created: createdAt, due: dueDate, estimate: estimate,
                                     states: team.states.nodes.map(\.state).sorted(by: LinearState.inWorkflow), comments: said.sorted { $0.date < $1.date },
                                     children: children.nodes.sorted { ($0.subIssueSortOrder ?? 0) < ($1.subIssueSortOrder ?? 0) }.map(\.issue),
                                     links: attachments.nodes.compactMap { link in URL(string: link.url).map { .init(title: link.title, url: $0) } })
            }
        }
        let issue: Issue
    }
}
