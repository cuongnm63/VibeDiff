import Foundation

/// A state that the issues of a team can have.
public struct LinearState: Hashable, Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable {
        case started, unstarted, triage, backlog, completed, canceled, duplicate

        /// Nothing is left to do.
        public var isDone: Bool { [.completed, .canceled, .duplicate].contains(self) }
    }

    public let id, name: String
    /// `#5e6ad2`
    public let color: String
    public let kind: Kind
    public let position: Double

    public init(id: String, name: String, color: String, kind: Kind, position: Double) {
        (self.id, self.name, self.color, self.kind, self.position) = (id, name, color, kind, position)
    }

    /// As lists show them: what is nearest to its end first.
    public static func inOrder(_ a: LinearState, _ b: LinearState) -> Bool {
        let kinds = Kind.allCases, first = kinds.firstIndex(of: a.kind)!, second = kinds.firstIndex(of: b.kind)!
        return first != second ? first < second : a.position != b.position ? a.position > b.position : a.name < b.name
    }

    /// As work goes through them, to choose one.
    static func inWorkflow(_ a: LinearState, _ b: LinearState) -> Bool {
        let kinds: [Kind] = [.triage, .backlog, .unstarted, .started, .completed, .canceled, .duplicate], first = kinds.firstIndex(of: a.kind)!, second = kinds.firstIndex(of: b.kind)!
        return first != second ? first < second : a.position < b.position
    }
}

public struct LinearLabel: Equatable, Sendable {
    public let name, color: String
    public init(name: String, color: String) { (self.name, self.color) = (name, color) }
}

public struct LinearProject: Hashable, Sendable, Identifiable {
    public let id, name: String
    public init(id: String, name: String) { (self.id, self.name) = (id, name) }
}

public struct LinearIssue: Equatable, Sendable, Identifiable {
    public let id: String
    /// `TEA-12`
    public let number: String
    public let title: String
    public let url: URL
    /// That Linear suggests for it.
    public let branch: String
    public let state: LinearState
    /// 1 is urgent, 4 is low, 0 is none.
    public let priority: Int
    public let labels: [LinearLabel]
    public let project: LinearProject?
    public let updated: Date

    public init(id: String, number: String, title: String, url: URL, branch: String, state: LinearState, priority: Int = 0, labels: [LinearLabel] = [], project: LinearProject? = nil, updated: Date) {
        (self.id, self.number, self.title, self.url, self.branch) = (id, number, title, url, branch)
        (self.state, self.priority, self.labels, self.project, self.updated) = (state, priority, labels, project, updated)
    }

    public var priorityName: String {
        switch priority {
        case 1: "Urgent"
        case 2: "High"
        case 3: "Medium"
        case 4: "Low"
        default: "No priority"
        }
    }

    /// The number of an issue in the name of a branch; only the `teams` tell it from other words, such as `utf-8`.
    public static func number(in branch: String, teams: Set<String>) -> String? {
        branch.matches(of: /([A-Za-z][A-Za-z0-9]*)-([0-9]+)(?![A-Za-z0-9])/).lazy.map { (team: $0.1.uppercased(), number: $0.2) }
            .first { teams.contains($0.team) }.map { "\($0.team)-\($0.number)" }
    }
}

public struct LinearComment: Equatable, Sendable, Identifiable {
    public let id: String
    public let author: String
    public let date: Date
    public let body: String
    /// The comment it answers.
    public let parent: String?
    public let isResolved: Bool

    public init(id: String, author: String, date: Date, body: String, parent: String? = nil, isResolved: Bool = false) {
        (self.id, self.author, self.date, self.body, self.parent, self.isResolved) = (id, author, date, body, parent, isResolved)
    }
}

public struct LinearDetails: Equatable, Sendable {
    public struct Link: Equatable, Sendable {
        public let title: String, url: URL
        public init(title: String, url: URL) { (self.title, self.url) = (title, url) }
    }

    public let issue: LinearIssue
    public let body: String
    public let team: String
    public let assignee, creator: String?
    public let created: Date
    /// `2026-12-31`
    public let due: String?
    public let estimate: Double?
    /// Those it can get.
    public let states: [LinearState]
    /// The oldest first.
    public let comments: [LinearComment]
    /// Such as its pull requests.
    public let links: [Link]

    public init(issue: LinearIssue, body: String = "", team: String = "", assignee: String? = nil, creator: String? = nil, created: Date, due: String? = nil, estimate: Double? = nil,
                states: [LinearState] = [], comments: [LinearComment] = [], links: [Link] = []) {
        (self.issue, self.body, self.team, self.assignee, self.creator, self.created) = (issue, body, team, assignee, creator, created)
        (self.due, self.estimate, self.states, self.comments, self.links) = (due, estimate, states, comments, links)
    }

    /// Each with its answers, the oldest first.
    public var threads: [[LinearComment]] {
        let known = Set(comments.map(\.id)), answers = Dictionary(grouping: comments.filter { $0.parent.map(known.contains) == true }) { $0.parent! }
        return comments.filter { $0.parent.map(known.contains) != true }.map { [$0] + (answers[$0.id] ?? []) }
    }
}

/// The open issues that are assigned to the user.
public struct LinearInbox: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public let state: LinearState
        public let issues: [LinearIssue]
    }

    public let viewer: String
    public let workspace: String
    /// The keys of its teams, the `TEA` in `TEA-12`.
    public let teams: Set<String>
    public let issues: [LinearIssue]

    public init(viewer: String, workspace: String, teams: Set<String>, issues: [LinearIssue]) {
        (self.viewer, self.workspace, self.teams, self.issues) = (viewer, workspace, teams, issues)
    }

    /// Each team has states of its own, often with the same names; those are one group.
    /// `projects`: the `id`s of those whose issues are wanted; none means all.
    public func groups(of projects: Set<String> = []) -> [Group] {
        struct Key: Hashable { let kind: LinearState.Kind, name: String }
        func urgency(_ issue: LinearIssue) -> Int { issue.priority == 0 ? 5 : issue.priority }
        let wanted = projects.isEmpty ? issues : issues.filter { $0.project.map { projects.contains($0.id) } == true }
        return Dictionary(grouping: wanted) { Key(kind: $0.state.kind, name: $0.state.name) }.values.map { issues in
            Group(state: issues.map(\.state).min(by: LinearState.inOrder)!, issues: issues.sorted { urgency($0) != urgency($1) ? urgency($0) < urgency($1) : $0.updated > $1.updated })
        }.sorted { LinearState.inOrder($0.state, $1.state) }
    }
}

public enum LinearProblem: Error, Equatable, Sendable {
    case notLoggedIn, offline, failed(String)

    public var text: String {
        switch self {
        case .notLoggedIn: "Linear does not accept the API key. It may be incomplete, or it was taken back."
        case .offline: "Linear cannot be reached."
        case .failed(let reason): reason
        }
    }
}
