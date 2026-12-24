import Foundation

/// Also a merge request, as GitLab calls them.
public struct PullRequestID: Hashable, Sendable {
    /// `owner/name`, on GitLab also `group/subgroup/name`
    public let repository: String
    public let number: Int
    public let service: ReviewService

    public init(repository: String, number: Int, service: ReviewService = .gitHub) {
        self.repository = repository
        self.number = number
        self.service = service
    }

    /// `#12`, on GitLab `!12`
    public var label: String { "\(service.sign)\(number)" }
}

public enum ReviewState: String, Decodable, Sendable {
    case approved = "APPROVED", changesRequested = "CHANGES_REQUESTED", commented = "COMMENTED", dismissed = "DISMISSED", pending = "PENDING"
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum CheckState: Equatable, Sendable { case passed, failed, running, skipped }

public struct PullRequestCheck: Equatable, Sendable {
    public let name: String
    public let state: CheckState
    public let url: URL?
}

/// What a list shows about a pull request.
public struct PullRequest: Equatable, Sendable {
    public enum State: Sendable { case open, draft, merged, closed }

    public let id: PullRequestID
    public let title: String
    public let state: State
    public let author: String
    public let updated: Date
    public let mergedBy: String?
    /// nil without any.
    public let checks: CheckState?
    /// What the branch rules of the repository still want; nil when they want nothing.
    public let decision: Decision?
    public let canMerge: Bool
    /// The latest review of the user.
    public let ownReview: ReviewState?

    func reviewed(_ state: ReviewState) -> PullRequest {
        PullRequest(id: id, title: title, state: self.state, author: author, updated: updated, mergedBy: mergedBy, checks: checks, decision: decision, canMerge: canMerge, ownReview: state)
    }

    public enum Decision: String, Sendable { case approved = "APPROVED", changesRequested = "CHANGES_REQUESTED", reviewRequired = "REVIEW_REQUIRED" }
}

public struct ReviewInbox: Equatable, Sendable {
    public enum Group: String, CaseIterable, Sendable { case waiting, reviewing, own }

    public let viewer: String
    public let groups: [Group: [PullRequest]]
    /// Why some are missing, such as an organization that wants a single sign-on first.
    public let warning: String?

    public subscript(group: Group) -> [PullRequest] { groups[group] ?? [] }

    /// With the user's reviews that GitHub's search does not know yet.
    public func reviewed(_ answers: [PullRequestID: ReviewState]) -> ReviewInbox {
        let moved = self[.waiting].compactMap { pull in answers[pull.id].map(pull.reviewed) }
        guard !moved.isEmpty else { return self }
        var groups = groups
        groups[.waiting] = self[.waiting].filter { answers[$0.id] == nil }
        groups[.reviewing] = moved + self[.reviewing].filter { pull in !moved.contains { $0.id == pull.id } }
        return ReviewInbox(viewer: viewer, groups: groups, warning: warning)
    }
}

public struct PullRequestReviewer: Equatable, Sendable {
    public let name: String
    public let isTeam: Bool
    /// nil: was asked, and has not answered.
    public let state: ReviewState?
}

/// Somebody who can be asked for a review.
public struct ReviewerCandidate: Hashable, Sendable {
    /// As `PullRequestReviewer` names them.
    public let name: String
    /// The full name, if it says more.
    public let detail: String
    /// What the service knows them by.
    let key: String
    /// A team of people, such as `dev-front-end` on GitHub.
    public let isTeam: Bool

    public init(name: String, detail: String = "", key: String? = nil, isTeam: Bool = false) {
        (self.name, self.detail, self.key, self.isTeam) = (name, detail == name ? "" : detail, key ?? name, isTeam)
    }
}

/// A comment or a review.
public struct PullRequestEvent: Equatable, Sendable {
    public struct LineComment: Equatable, Sendable {
        public let path: String
        /// From 1; nil for the file as a whole, or a line that is gone.
        public let line: Int?
        public let body: String
        /// As `PullRequestThread.Comment` has it.
        public internal(set) var id: Int64?
    }

    public let id: String
    public let author: String
    public let date: Date
    public let body: String
    /// nil for a comment.
    public let review: ReviewState?
    public let comments: [LineComment]
}

/// Where in a pull request a comment on code is.
public struct CodeSpot: Hashable, Sendable {
    public let path: String
    /// From 1. GitHub shows the comment below the last one.
    public let lines: ClosedRange<Int>
    /// In the version before the changes, for lines that were removed.
    public let isOld: Bool

    public init(path: String, lines: ClosedRange<Int>, isOld: Bool) {
        self.path = path
        self.lines = lines
        self.isOld = isOld
    }
}

/// The lines of a new comment in both versions: every service counts them in its own way.
public struct CommentPlace: Equatable, Sendable {
    public let spot: CodeSpot
    public let oldPath: String
    public let first, last: CodeLine

    public init(spot: CodeSpot, oldPath: String, first: CodeLine, last: CodeLine) {
        self.spot = spot
        self.oldPath = oldPath
        self.first = first
        self.last = last
    }
}

public struct CodeLine: Equatable, Sendable {
    public enum Kind: Sendable { case added, removed, unchanged }

    public let kind: Kind
    /// From 1. For an added line `old` is the one that would follow it in the old version, and the other way round.
    public let old, new: Int
}

extension FileDiff {
    /// `line` from 0.
    public func codeLine(_ line: Int, isOld: Bool) -> CodeLine {
        if let hunk = hunks.first(where: { (isOld ? $0.old : $0.new).contains(line) }) {
            return isOld ? CodeLine(kind: .removed, old: line + 1, new: hunk.new.lowerBound + 1) : CodeLine(kind: .added, old: hunk.old.upperBound + 1, new: line + 1)
        }
        let before = hunks.last { (isOld ? $0.old : $0.new).upperBound <= line }, shift = before.map { $0.old.upperBound - $0.new.upperBound } ?? 0
        return CodeLine(kind: .unchanged, old: (isOld ? line : line + shift) + 1, new: (isOld ? line - shift : line) + 1)
    }
}

/// Comments on the same lines that answer each other.
public struct PullRequestThread: Equatable, Sendable {
    public struct Comment: Equatable, Sendable {
        public let id: Int64
        public let author: String
        public let date: Date
        public let body: String
    }

    public let id: String
    /// On GitLab and Bitbucket where it was begun; GitHub also tells the first of several lines.
    public let spot: CodeSpot
    public let isResolved: Bool
    /// The first 50; never empty.
    public let comments: [Comment]
    /// Its lines were changed since; `spot` is where they were.
    public internal(set) var isOutdated = false
    public internal(set) var canResolve = true
    /// The last lines it is about, as they were; empty where the service does not tell them.
    public internal(set) var code: [Line] = []

    public struct Line: Equatable, Sendable {
        public let kind: CodeLine.Kind
        /// From 1, in the version that has the line.
        public let number: Int
        public let text: String
    }

    static let shownLines = 4

    /// The end of a piece of a diff, such as `@@ -1,3 +1,4 @@` with the lines below it.
    static func lines(ofHunk text: String) -> [Line] {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let header = rows.first?.firstMatch(of: /^@@ -(\d+)(?:,\d+)? \+(\d+)/), var old = Int(header.1), var new = Int(header.2) else { return [] }
        var lines: [Line] = []
        for row in rows.dropFirst() {
            let text = String(row.dropFirst())
            switch row.first {
            case "+": lines.append(Line(kind: .added, number: new, text: text)); new += 1
            case "-": lines.append(Line(kind: .removed, number: old, text: text)); old += 1
            case "\\": break
            default: lines.append(Line(kind: .unchanged, number: new, text: text)); old += 1; new += 1
            }
        }
        return lines.suffix(shownLines)
    }
}

public struct PullRequestDetails: Equatable, Sendable {
    public let summary: PullRequest
    public let body: String
    public let url: URL
    /// All 0 until the files are known, where a service does not tell them along with the rest.
    public fileprivate(set) var additions, deletions, fileCount: Int
    public let headBranch, baseBranch: String
    public let headCommit, baseCommit: String
    public let isOwn: Bool
    public let checks: [PullRequestCheck]
    public let reviewers: [PullRequestReviewer]
    /// The latest 50 of each kind, oldest first.
    public let events: [PullRequestEvent]
    /// Those whose lines are still there, in the latest commit.
    public let threads: [PullRequestThread]
    public internal(set) var outdatedThreads: [PullRequestThread] = []
    /// The commit that the user approved, if that is their latest word.
    public let approvedCommit: String?
    /// The head of the target branch at the last push, which GitLab wants to know for a comment.
    var startCommit: String?
    /// nil if the user may not merge it, or it is not open.
    public internal(set) var merging: MergeOptions?

    public var id: PullRequestID { summary.id }
    public var isApprovedByViewer: Bool { approvedCommit == headCommit }

    public func counting(_ files: [PullRequestFile]) -> PullRequestDetails {
        guard fileCount == 0 else { return self }
        var counted = self
        (counted.additions, counted.deletions, counted.fileCount) = (files.map(\.additions).reduce(0, +), files.map(\.deletions).reduce(0, +), files.count)
        return counted
    }
}

public struct PullRequestFile: Equatable, Sendable {
    public let file: ChangedFile
    public let additions, deletions: Int
}

/// What is sent in the user's name.
public enum ReviewAnswer: Equatable, Sendable { case approve, requestChanges, comment }

// MARK: What GitHub answers

enum GitHubAnswer {
    struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let message: String }
        let data: T?
        let errors: [Failure]?
    }

    struct Person: Decodable { let login: String }

    struct Row: Decodable {
        struct Repository: Decodable { let nameWithOwner: String }
        struct Review: Decodable {
            struct Commit: Decodable { let oid: String }
            let state: ReviewState
            let commit: Commit?
        }
        struct Rollup: Decodable { let state: String }

        let number: Int
        let title: String
        let state: String
        let isDraft: Bool
        let reviewDecision: String?
        let mergeStateStatus: String?
        let updatedAt: Date
        let repository: Repository
        let author: Person?
        let mergedBy: Person?
        let viewerLatestReview: Review?
        let statusCheckRollup: Rollup?

        static let fields = """
        number title state isDraft reviewDecision mergeStateStatus updatedAt repository { nameWithOwner } author { login } mergedBy { login } \
        viewerLatestReview { state commit { oid } } statusCheckRollup { state }
        """

        var pullRequest: PullRequest {
            PullRequest(id: .init(repository: repository.nameWithOwner, number: number), title: title,
                        state: state == "MERGED" ? .merged : state == "CLOSED" ? .closed : isDraft ? .draft : .open,
                        author: author?.login ?? "ghost", updated: updatedAt, mergedBy: mergedBy?.login,
                        checks: statusCheckRollup.map { $0.state == "SUCCESS" ? .passed : ["FAILURE", "ERROR"].contains($0.state) ? .failed : .running },
                        decision: reviewDecision.flatMap(PullRequest.Decision.init), canMerge: mergeStateStatus == "CLEAN",
                        ownReview: viewerLatestReview?.state)
        }
    }

    struct Inbox: Decodable {
        struct Found: Decodable { let nodes: [Row?] }
        let viewer: Person
        let waiting, reviewing, own: Found

        static func query(_ repositories: [String]) -> String {
            let place = repositories.map { " repo:\($0)" }.joined()
            return """
            query {
              viewer { login }
              waiting: search(query: "is:pr is:open archived:false\(place) review-requested:@me sort:updated-desc", type: ISSUE, first: 50) { nodes { ...row } }
              reviewing: search(query: "is:pr is:open archived:false\(place) reviewed-by:@me -review-requested:@me -author:@me sort:updated-desc", type: ISSUE, first: 30) { nodes { ...row } }
              own: search(query: "is:pr is:open archived:false\(place) author:@me sort:updated-desc", type: ISSUE, first: 30) { nodes { ...row } }
            }
            fragment row on PullRequest { \(Row.fields) }
            """
        }
    }

    struct Details: Decodable {
        struct Repository: Decodable {
            let pullRequest: Pull?
            let mergeCommitAllowed, squashMergeAllowed, rebaseMergeAllowed: Bool?
            let viewerDefaultMergeMethod, viewerPermission: String?

            var details: PullRequestDetails? {
                guard let pullRequest else { return nil }
                var details = pullRequest.details
                guard pullRequest.row.state == "OPEN", ["ADMIN", "MAINTAIN", "WRITE"].contains(viewerPermission) else { return details }
                let methods: [(String, MergeMethod, Bool?)] = [("MERGE", .merge, mergeCommitAllowed), ("SQUASH", .squash, squashMergeAllowed), ("REBASE", .rebaseFastForward, rebaseMergeAllowed)]
                details.merging = MergeOptions(methods.filter { $0.2 == true }.map(\.1), usual: methods.first { $0.0 == viewerDefaultMergeMethod }?.1, blocker: pullRequest.blocker)
                return details
            }
        }
        struct List<T: Decodable>: Decodable { let nodes: [T?] }
        struct Check: Decodable {
            let name, status, conclusion, detailsUrl, context, state, targetUrl: String?

            var check: PullRequestCheck? {
                guard let name = name ?? context else { return nil }
                let result = conclusion ?? state ?? ""
                let state: CheckState = if let status, status != "COMPLETED" { .running } else {
                    switch result {
                    case "SUCCESS": .passed
                    case "SKIPPED", "NEUTRAL": .skipped
                    case "PENDING", "EXPECTED": .running
                    default: .failed
                    }
                }
                return PullRequestCheck(name: name, state: state, url: (detailsUrl ?? targetUrl).flatMap(URL.init))
            }
        }
        struct Rollup: Decodable { let contexts: List<Check> }
        struct Request: Decodable {
            struct Reviewer: Decodable { let login, name: String? }
            let requestedReviewer: Reviewer?
        }
        struct Latest: Decodable { let state: ReviewState; let author: Person? }
        struct Comment: Decodable { let id: String; let author: Person?; let body: String; let createdAt: Date }
        struct Review: Decodable {
            struct Line: Decodable { let fullDatabaseId: String?; let path: String; let line: Int?; let body: String }
            let id: String
            let author: Person?
            let state: ReviewState
            let body: String
            let submittedAt: Date?
            let comments: List<Line>
        }
        struct Thread: Decodable {
            struct Comment: Decodable {
                /// A string, because these numbers do not fit in GraphQL's integers.
                let fullDatabaseId: String?
                let author: Person?
                let body: String
                let createdAt: Date
            }
            struct Code: Decodable { let diffHunk: String? }
            let id, path, diffSide: String
            let isResolved: Bool
            let line, startLine, originalLine, originalStartLine: Int?
            let viewerCanResolve, viewerCanUnresolve: Bool?
            let comments: List<Comment>
            let code: List<Code>?

            var thread: PullRequestThread? {
                let said = comments.nodes.compactMap(\.self).compactMap { comment in
                    comment.fullDatabaseId.flatMap(Int64.init).map { PullRequestThread.Comment(id: $0, author: comment.author?.login ?? "ghost", date: comment.createdAt, body: comment.body) }
                }
                guard let last = line ?? originalLine, last > 0, !said.isEmpty else { return nil }
                let first = (line == nil ? originalStartLine : startLine).map { min(max(1, $0), last) } ?? last
                return PullRequestThread(id: id, spot: CodeSpot(path: path, lines: first...last, isOld: diffSide == "LEFT"), isResolved: isResolved, comments: said, isOutdated: line == nil,
                                         canResolve: (isResolved ? viewerCanUnresolve : viewerCanResolve) ?? true, code: (code?.nodes.first ?? nil)?.diffHunk.map(PullRequestThread.lines) ?? [])
            }
        }
        struct Pull: Decodable {
            let row: Row
            let body: String
            let url: URL
            let additions, deletions, changedFiles: Int
            let headRefName, baseRefName, headRefOid, baseRefOid: String
            let viewerDidAuthor: Bool
            let isMergeQueueEnabled: Bool?
            let rollup: Rollup?
            let reviewRequests: List<Request>?
            let latestReviews: List<Latest>?
            let comments: List<Comment>
            let reviews: List<Review>?
            let reviewThreads: List<Thread>?

            enum CodingKeys: String, CodingKey {
                case body, url, additions, deletions, changedFiles, headRefName, baseRefName, headRefOid, baseRefOid, viewerDidAuthor, isMergeQueueEnabled, rollup
                case reviewRequests, latestReviews, comments, reviews, reviewThreads
            }

            init(from decoder: any Decoder) throws {
                row = try Row(from: decoder)
                let values = try decoder.container(keyedBy: CodingKeys.self)
                body = try values.decode(String.self, forKey: .body)
                url = try values.decode(URL.self, forKey: .url)
                additions = try values.decode(Int.self, forKey: .additions)
                deletions = try values.decode(Int.self, forKey: .deletions)
                changedFiles = try values.decode(Int.self, forKey: .changedFiles)
                headRefName = try values.decode(String.self, forKey: .headRefName)
                baseRefName = try values.decode(String.self, forKey: .baseRefName)
                headRefOid = try values.decode(String.self, forKey: .headRefOid)
                baseRefOid = try values.decode(String.self, forKey: .baseRefOid)
                viewerDidAuthor = try values.decode(Bool.self, forKey: .viewerDidAuthor)
                isMergeQueueEnabled = try values.decodeIfPresent(Bool.self, forKey: .isMergeQueueEnabled)
                rollup = try values.decodeIfPresent(Rollup.self, forKey: .rollup)
                reviewRequests = try values.decodeIfPresent(List<Request>.self, forKey: .reviewRequests)
                latestReviews = try values.decodeIfPresent(List<Latest>.self, forKey: .latestReviews)
                comments = try values.decode(List<Comment>.self, forKey: .comments)
                reviews = try values.decodeIfPresent(List<Review>.self, forKey: .reviews)
                reviewThreads = try values.decodeIfPresent(List<Thread>.self, forKey: .reviewThreads)
            }

            /// Also for those who could push it through: that is done on GitHub.
            var blocker: String? {
                if row.isDraft { return "It is a draft" }
                if isMergeQueueEnabled == true { return "\(baseRefName) has a merge queue" }
                switch row.mergeStateStatus {
                case "CLEAN", "UNSTABLE", "HAS_HOOKS": return nil
                case "DIRTY": return "Conflicts with \(baseRefName)"
                case "BEHIND": return "Behind \(baseRefName)"
                case "BLOCKED":
                    switch row.pullRequest.decision {
                    case .changesRequested: return "Changes were requested"
                    case .reviewRequired: return "Needs an approval"
                    default: return "Rules of \(baseRefName) are not met"
                    }
                default: return "GitHub is still checking"
                }
            }

            var details: PullRequestDetails {
                let asked = (reviewRequests?.nodes ?? []).compactMap { $0?.requestedReviewer }.compactMap { reviewer in
                    (reviewer.login ?? reviewer.name).map { PullRequestReviewer(name: $0, isTeam: reviewer.login == nil, state: nil) }
                }
                // Asked again after a review: the old answer does not count.
                let answered = (latestReviews?.nodes ?? []).compactMap(\.self).filter { $0.state != .pending }
                    .map { PullRequestReviewer(name: $0.author?.login ?? "ghost", isTeam: false, state: $0.state) }
                    .filter { review in !asked.contains { $0.name == review.name } && (review.name != row.author?.login || review.state != .commented) }
                let said = comments.nodes.compactMap(\.self).map {
                    PullRequestEvent(id: $0.id, author: $0.author?.login ?? "ghost", date: $0.createdAt, body: $0.body, review: nil, comments: [])
                }
                let reviewed = (reviews?.nodes ?? []).compactMap(\.self).compactMap { review -> PullRequestEvent? in
                    guard let date = review.submittedAt, review.state != .pending else { return nil }
                    let lines = review.comments.nodes.compactMap(\.self).map { PullRequestEvent.LineComment(path: $0.path, line: $0.line, body: $0.body, id: $0.fullDatabaseId.flatMap(Int64.init)) }
                    if review.state == .commented, review.body.isEmpty, lines.isEmpty { return nil }
                    return PullRequestEvent(id: review.id, author: review.author?.login ?? "ghost", date: date, body: review.body, review: review.state, comments: lines)
                }
                let threads = (reviewThreads?.nodes ?? []).compactMap { $0?.thread }
                return PullRequestDetails(
                    summary: row.pullRequest, body: body, url: url, additions: additions, deletions: deletions, fileCount: changedFiles,
                    headBranch: headRefName, baseBranch: baseRefName, headCommit: headRefOid, baseCommit: baseRefOid, isOwn: viewerDidAuthor,
                    checks: (rollup?.contexts.nodes ?? []).compactMap { $0?.check }, reviewers: answered + asked,
                    events: (said + reviewed).sorted { $0.date < $1.date },
                    threads: threads.filter { !$0.isOutdated }, outdatedThreads: threads.filter(\.isOutdated),
                    approvedCommit: row.viewerLatestReview.flatMap { $0.state == .approved ? $0.commit?.oid : nil })
            }
        }
        let repository: Repository?

        static let query = """
        query($owner: String!, $name: String!, $number: Int!) {
          repository(owner: $owner, name: $name) { mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed viewerDefaultMergeMethod viewerPermission pullRequest(number: $number) {
            \(Row.fields)
            body url additions deletions changedFiles headRefName baseRefName headRefOid baseRefOid viewerDidAuthor isMergeQueueEnabled
            rollup: statusCheckRollup { contexts(first: 100) { nodes {
              ... on CheckRun { name status conclusion detailsUrl } ... on StatusContext { context state targetUrl } } } }
            reviewRequests(first: 30) { nodes { requestedReviewer { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Team { name } } } }
            latestReviews(first: 50) { nodes { state author { login } } }
            comments(last: 50) { nodes { id author { login } body createdAt } }
            reviews(last: 50) { nodes { id author { login } state body submittedAt comments(first: 20) { nodes { fullDatabaseId path line body } } } }
            reviewThreads(last: 100) { nodes { id path diffSide isResolved line startLine originalLine originalStartLine viewerCanResolve viewerCanUnresolve
              code: comments(first: 1) { nodes { diffHunk } }
              comments(first: 50) { nodes { fullDatabaseId author { login } body createdAt } } } }
          } }
        }
        """
    }

    struct Resolve: Decodable {
        struct Sent: Decodable {
            struct Thread: Decodable { let isResolved: Bool }
            let thread: Thread?
        }
        let sent: Sent?

        static func query(_ isResolved: Bool) -> String { "mutation($id: ID!) { sent: \(isResolved ? "resolveReviewThread" : "unresolveReviewThread")(input: { threadId: $id }) { thread { isResolved } } }" }
    }

    struct File: Decodable {
        let filename: String
        let previous_filename: String?
        let status: String
        let additions, deletions: Int
    }

    /// `slug` is what a request names; `name` what the pull request shows.
    struct Team: Decodable {
        struct Repositories: Decodable { let nodes: [Repository] }
        struct Repository: Decodable { let nameWithOwner: String }
        let slug, name: String
        let repositories: Repositories
    }

    struct Teams: Decodable {
        struct Organization: Decodable { let teams: Page }
        struct Page: Decodable { let pageInfo: PageInfo; let nodes: [Team] }
        struct PageInfo: Decodable { let hasNextPage: Bool; let endCursor: String? }
        /// nil for a person.
        let organization: Organization?

        /// The search finds similar names too.
        static let query = """
        query($owner: String!, $name: String!, $after: String) { organization(login: $owner) { teams(first: 100, after: $after) {
          pageInfo { hasNextPage endCursor } nodes { slug name repositories(first: 20, query: $name) { nodes { nameWithOwner } } } } } }
        """
    }
}
