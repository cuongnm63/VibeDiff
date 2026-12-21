import CryptoKit
import Foundation

/// Asks a GitLab server, gitlab.com or a company's own, through `glab`, the user's GitLab CLI, which knows their login.
public struct GitLabClient: ReviewClient {
    private let glab: ReviewTool
    private let host: String
    private let repositories: [String]

    /// nil without `glab` on the PATH of `environment`, the login shell's.
    /// `repositories`: the only ones whose merge requests are listed; all if empty.
    public init?(host: String, repositories: [String] = [], environment: [String: String]) {
        guard let executable = LoginEnvironment.executable(named: "glab", path: environment["PATH"]) else { return nil }
        (self.host, self.repositories) = (host, repositories)
        // They change what is printed, or where it goes. A token in the environment stays: it can be the login.
        var environment = environment.filter { !["GLAB_DEBUG_HTTP", "DEBUG", "FORCE_COLOR", "CLICOLOR_FORCE", "GITLAB_HOST", "GITLAB_URI", "GITLAB_URL", "GITLAB_REPO"].contains($0.key) }
        environment.merge(["GLAB_CHECK_UPDATE": "false", "GLAB_SEND_TELEMETRY": "false", "NO_PROMPT": "true", "NO_COLOR": "1"]) { $1 }
        glab = ReviewTool(service: .gitLab, executable: executable, environment: environment)
    }

    // MARK: Reading

    public func inbox() async throws -> ReviewInbox {
        for name in repositories { _ = try ReviewTool.parts(name) }
        let answer = try await ask(GitLabAnswer.Inbox.query(repositories), as: GitLabAnswer.Inbox.self)
        guard let user = answer.currentUser else { throw ReviewProblem.notLoggedIn(.gitLab) }
        func isWanted(_ pull: PullRequest) -> Bool { repositories.count < 2 || repositories.contains { $0.caseInsensitiveCompare(pull.id.repository) == .orderedSame } }
        func rows(_ found: GitLabAnswer.List<GitLabAnswer.Row>) -> [PullRequest] { found.nodes.compactMap { $0?.pullRequest(viewer: user.username) }.filter(isWanted) }
        let asked = rows(user.asked).filter { $0.author != user.username }
        return ReviewInbox(viewer: user.username,
                           groups: [.waiting: asked.filter { $0.ownReview == nil }, .reviewing: asked.filter { $0.ownReview != nil }, .own: rows(user.own)],
                           warning: nil)
    }

    public func details(of id: PullRequestID) async throws -> PullRequestDetails {
        _ = try ReviewTool.parts(id.repository)
        let answer = try await ask(GitLabAnswer.Details.query, ["path": id.repository, "number": String(id.number)], as: GitLabAnswer.Details.self)
        guard let pull = answer.project?.mergeRequest else { throw ReviewProblem.failed("This merge request cannot be read.") }
        return try pull.details(viewer: answer.currentUser?.username ?? "", isSquashFixed: answer.project?.squashReadOnly == true)
    }

    public func files(of pull: PullRequestDetails) async throws -> [PullRequestFile] {
        async let listed = run(["\(try Self.path(pull.id))/diffs?per_page=100", "--paginate", "--output", "ndjson"])
        async let counted = ask(GitLabAnswer.Stats.query, ["path": pull.id.repository, "number": String(pull.id.number)], as: GitLabAnswer.Stats.self)
        let stats = Dictionary((try await counted.project?.mergeRequest?.diffStats ?? []).map { ($0.path, $0) }) { first, _ in first }
        let revision = FileRevision(commit: pull.headCommit, parent: pull.baseCommit, pullRequest: pull.id)
        return try await listed.split(separator: UInt8(ascii: "\n")).map { line in
            let file = try JSONDecoder().decode(GitLabAnswer.File.self, from: line)
            let status: ChangedFile.Status = file.new_file ? .added : file.deleted_file ? .deleted : file.renamed_file ? .renamed : .modified
            let count = stats[file.new_path]
            return PullRequestFile(file: ChangedFile(path: file.new_path, oldPath: status == .renamed ? file.old_path : nil, status: status, revision: revision),
                                   additions: count?.additions ?? 0, deletions: count?.deletions ?? 0)
        }
    }

    public func content(of path: String, at commit: String, in id: PullRequestID) async throws -> FileContent {
        FileContent.decode(try await run(["\(try Self.project(id))/repository/files/\(ReviewTool.escaped(path))/raw?ref=\(commit)"], limit: FileContent.sizeLimit))
    }

    // MARK: Writing

    public func send(_ answer: ReviewAnswer, _ body: String, to id: PullRequestID, commit: String) async throws {
        let path = try Self.path(id)
        switch answer {
        case .comment: return try await post(["body": body], to: "\(path)/notes")
        // GitLab refuses it if the head is another one by now.
        case .approve: try await post(["sha": commit], to: "\(path)/approve")
        case .requestChanges:
            let sent = try await ask(GitLabAnswer.RequestChanges.query, ["path": id.repository, "number": String(id.number)], as: GitLabAnswer.RequestChanges.self)
            if let error = sent.mergeRequestRequestChanges?.errors.first { throw ReviewProblem.failed(error) }
        }
        guard !body.isEmpty else { return }
        do { try await post(["body": body], to: "\(path)/notes") } catch {
            throw ReviewProblem.failed("Your review was sent, but not the text with it. \((error as? ReviewProblem)?.text ?? error.localizedDescription)")
        }
    }

    public func comment(_ body: String, on place: CommentPlace, of pull: PullRequestDetails) async throws {
        let path = place.spot.path, last = place.last
        func lines(_ line: CodeLine) -> [String: any Sendable] {
            switch line.kind {
            case .added: ["new_line": line.new]
            case .removed: ["old_line": line.old]
            case .unchanged: ["old_line": line.old, "new_line": line.new]
            }
        }
        var position: [String: any Sendable] = ["position_type": "text", "base_sha": pull.baseCommit, "head_sha": pull.headCommit, "start_sha": pull.startCommit ?? pull.baseCommit,
                                                "old_path": place.oldPath, "new_path": path]
        position.merge(lines(last)) { $1 }
        if place.spot.lines.count > 1 {
            let name = Insecure.SHA1.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
            func end(_ line: CodeLine) -> [String: any Sendable] {
                var end = lines(line)
                end["line_code"] = "\(name)_\(line.old)_\(line.new)"
                if line.kind != .unchanged { end["type"] = line.kind == .removed ? "old" : "new" }
                return end
            }
            position["line_range"] = ["start": end(place.first), "end": end(last)]
        }
        try await post(["body": body, "position": position], to: "\(try Self.path(pull.id))/discussions")
    }

    public func reply(_ body: String, to thread: PullRequestThread, of id: PullRequestID) async throws {
        try await post(["body": body], to: "\(try Self.path(id))/discussions/\(ReviewTool.escaped(thread.id))/notes")
    }

    public func resolve(_ thread: PullRequestThread, _ isResolved: Bool, of id: PullRequestID) async throws {
        try await post(["resolved": isResolved], to: "\(try Self.path(id))/discussions/\(ReviewTool.escaped(thread.id))", method: "PUT")
    }

    private struct User: Decodable { let id: Int, username: String, name: String? }
    private struct Asked: Decodable { let reviewers: [User]? }

    public func candidates(for pull: PullRequestDetails) async throws -> [ReviewerCandidate] {
        let output = try await run(["\(try Self.project(pull.id))/users?per_page=100", "--paginate", "--output", "ndjson"])
        return try output.split(separator: UInt8(ascii: "\n")).map { line in
            let user = try JSONDecoder().decode(User.self, from: line)
            return ReviewerCandidate(name: user.username, detail: user.name ?? "", key: String(user.id))
        }
    }

    /// GitLab takes the whole list, so it is read first.
    public func request(_ people: [ReviewerCandidate], for pull: PullRequestDetails) async throws {
        let path = try Self.path(pull.id), decoder = JSONDecoder()
        let before = try decoder.decode(Asked.self, from: try await run([path])).reviewers ?? [], wanted = Set(before.map(\.id) + people.compactMap { Int($0.key) })
        let output = try await run([path, "--method", "PUT"], input: JSONSerialization.data(withJSONObject: ["reviewer_ids": wanted.sorted()]))
        let now = Set(try decoder.decode(Asked.self, from: output).reviewers?.map(\.id) ?? [])
        // Without a word, the free edition keeps only one.
        guard wanted.isSubset(of: now) else {
            throw ReviewProblem.failed("GitLab did not take all of them. Its free edition allows one reviewer for each merge request.")
        }
    }

    public func merge(_ pull: PullRequestDetails, by method: MergeMethod) async throws {
        try await post(["sha": pull.headCommit, "squash": method == .squash], to: "\(try Self.path(pull.id))/merge", method: "PUT")
    }

    private func post(_ fields: [String: any Sendable], to path: String, method: String = "POST") async throws {
        _ = try await run([path, "--method", method], input: JSONSerialization.data(withJSONObject: fields))
    }

    // MARK: Running glab

    private static func project(_ id: PullRequestID) throws -> String { "projects/\(try ReviewTool.parts(id.repository).joined(separator: "%2F"))" }
    private static func path(_ id: PullRequestID) throws -> String { "\(try project(id))/merge_requests/\(id.number)" }

    private func ask<T: Decodable>(_ query: String, _ variables: [String: any Sendable] = [:], as type: T.Type) async throws -> T {
        let output = try await run(["graphql", "--method", "POST"], input: JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let answer = try decoder.decode(GitHubAnswer.Envelope<T>.self, from: output)
            guard let data = answer.data else { throw ReviewProblem.failed(answer.errors?.first?.message ?? "GitLab gave no answer.") }
            return data
        } catch let error as DecodingError {
            throw ReviewProblem.failed("GitLab gave an answer that VibeDiff cannot read. (\(error))")
        }
    }

    private func run(_ arguments: [String], input: Data? = nil, limit: Int = .max) async throws -> Data {
        let (output, status, errors) = try await glab.run(input: input, limit: limit) { input in
            ["api"] + arguments + ["--hostname", host] + (input.map { ["--input", $0.path] } ?? [])
        }
        if status == 0 || status == nil { return output }
        throw Self.problem(status: status ?? 1, errors, output)
    }

    static func problem(status: Int32, _ errors: String, _ output: Data) -> ReviewProblem {
        if errors.contains("HTTP 401") || errors.contains("glab auth login") { return .notLoggedIn(.gitLab) }
        if errors.contains("HTTP 409") { return .failed("New commits were pushed in the meantime. Nothing was sent.") }
        return ReviewTool.problem(.gitLab, status: status, errors, prefix: "glab: ")
    }
}

// MARK: What GitLab answers

enum GitLabAnswer {
    struct List<T: Decodable>: Decodable { let nodes: [T?] }
    struct Person: Decodable { let username: String }

    struct Row: Decodable {
        struct Project: Decodable { let fullPath: String }
        struct Pipeline: Decodable { let status: String }
        struct Reviewer: Decodable {
            struct Interaction: Decodable { let reviewState: String? }
            let username: String
            let mergeRequestInteraction: Interaction?

            var state: ReviewState? {
                switch mergeRequestInteraction?.reviewState {
                case "APPROVED": .approved
                case "REQUESTED_CHANGES": .changesRequested
                case "REVIEWED": .commented
                default: nil
                }
            }
        }

        let iid, title, state: String
        let draft: Bool
        let detailedMergeStatus: String?
        let updatedAt: Date
        let project: Project
        let author, mergeUser: Person?
        let reviewers: List<Reviewer>?
        let headPipeline: Pipeline?

        static let fields = """
        iid title state draft detailedMergeStatus updatedAt project { fullPath } author { username } mergeUser { username } \
        reviewers(first: 20) { nodes { username mergeRequestInteraction { reviewState } } } headPipeline { status }
        """

        func pullRequest(viewer: String) -> PullRequest {
            let checks: CheckState? = switch headPipeline?.status {
            case nil, "SKIPPED", "CANCELED": nil
            case "SUCCESS", "MANUAL": .passed
            case "FAILED": .failed
            default: .running
            }
            let decision: PullRequest.Decision? = switch detailedMergeStatus {
            case "NOT_APPROVED": .reviewRequired
            case "REQUESTED_CHANGES": .changesRequested
            default: nil
            }
            return PullRequest(id: .init(repository: project.fullPath, number: Int(iid) ?? 0, service: .gitLab), title: title,
                               state: state == "merged" ? .merged : state == "closed" ? .closed : draft ? .draft : .open,
                               author: author?.username ?? "ghost", updated: updatedAt, mergedBy: mergeUser?.username, checks: checks, decision: decision,
                               canMerge: detailedMergeStatus == "MERGEABLE", ownReview: reviewers?.nodes.compactMap(\.self).first { $0.username == viewer }?.state)
        }
    }

    struct Inbox: Decodable {
        struct User: Decodable {
            let username: String
            let asked, own: List<Row>
        }
        let currentUser: User?

        /// GitLab takes one project; with several, the others are left out of the answer.
        static func query(_ repositories: [String]) -> String {
            let place = repositories.count == 1 ? "projectPath: \"\(repositories[0])\", " : ""
            return """
            query {
              currentUser {
                username
                asked: reviewRequestedMergeRequests(\(place)state: opened, sort: UPDATED_DESC, first: 50) { nodes { ...row } }
                own: authoredMergeRequests(\(place)state: opened, sort: UPDATED_DESC, first: 30) { nodes { ...row } }
              }
            }
            fragment row on MergeRequest { \(Row.fields) }
            """
        }
    }

    struct Details: Decodable {
        struct Project: Decodable { let mergeRequest: Pull?; let squashReadOnly: Bool? }
        struct Permissions: Decodable { let canMerge: Bool? }
        struct Summary: Decodable { let additions, deletions, fileCount: Int }
        struct Refs: Decodable { let baseSha: String?, headSha: String, startSha: String }
        struct Jobs: Decodable {
            struct Job: Decodable { let name, status: String?; let allowFailure: Bool?; let webPath: String? }
            let jobs: List<Job>?
        }
        struct Discussion: Decodable {
            struct Note: Decodable {
                struct Position: Decodable { let newLine, oldLine: Int?; let newPath, oldPath: String?; let diffRefs: Refs? }
                let id: String
                let system: Bool
                let author: Person?
                let createdAt: Date
                let body: String
                let position: Position?
            }
            let id: String
            let resolved: Bool
            let notes: List<Note>
        }
        struct Pull: Decodable {
            let row: Row
            let description: String?
            let webUrl: URL
            let diffStatsSummary: Summary?
            let sourceBranch, targetBranch: String
            let diffRefs: Refs?
            let approvedBy: List<Person>?
            let pipeline: Jobs?
            let discussions: List<Discussion>
            let squashOnMerge: Bool?
            let userPermissions: Permissions?

            enum CodingKeys: String, CodingKey {
                case description, webUrl, diffStatsSummary, sourceBranch, targetBranch, diffRefs, approvedBy, pipeline, discussions, squashOnMerge, userPermissions
            }

            init(from decoder: any Decoder) throws {
                row = try Row(from: decoder)
                let values = try decoder.container(keyedBy: CodingKeys.self)
                description = try values.decodeIfPresent(String.self, forKey: .description)
                webUrl = try values.decode(URL.self, forKey: .webUrl)
                diffStatsSummary = try values.decodeIfPresent(Summary.self, forKey: .diffStatsSummary)
                sourceBranch = try values.decode(String.self, forKey: .sourceBranch)
                targetBranch = try values.decode(String.self, forKey: .targetBranch)
                diffRefs = try values.decodeIfPresent(Refs.self, forKey: .diffRefs)
                approvedBy = try values.decodeIfPresent(List<Person>.self, forKey: .approvedBy)
                pipeline = try values.decodeIfPresent(Jobs.self, forKey: .pipeline)
                discussions = try values.decode(List<Discussion>.self, forKey: .discussions)
                squashOnMerge = try values.decodeIfPresent(Bool.self, forKey: .squashOnMerge)
                userPermissions = try values.decodeIfPresent(Permissions.self, forKey: .userPermissions)
            }

            /// `isSquashFixed`: the project squashes always or never, and says so in `squashOnMerge`.
            private func merging(isSquashFixed: Bool) -> MergeOptions? {
                guard row.state == "opened", userPermissions?.canMerge == true else { return nil }
                let usual: MergeMethod = squashOnMerge == true ? .squash : .merge
                return MergeOptions(isSquashFixed ? [usual] : [.merge, .squash], usual: usual, blocker: blocker)
            }

            private var blocker: String? {
                if row.draft { return "It is a draft" }
                return switch row.detailedMergeStatus {
                case "MERGEABLE": nil
                case nil, "UNCHECKED", "CHECKING", "PREPARING", "APPROVALS_SYNCING": "GitLab is still checking"
                case "CONFLICT": "Conflicts with \(targetBranch)"
                case "NEED_REBASE": "Behind \(targetBranch)"
                case "NOT_APPROVED": "Needs an approval"
                case "REQUESTED_CHANGES": "Changes were requested"
                case "CI_MUST_PASS": "Its pipeline has to pass"
                case "CI_STILL_RUNNING": "Its pipeline is still running"
                case "DISCUSSIONS_NOT_RESOLVED": "Threads are not resolved"
                case "BLOCKED_STATUS": "Waits for another merge request"
                default: "Rules of the project are not met"
                }
            }

            func details(viewer: String, isSquashFixed: Bool) throws -> PullRequestDetails {
                guard let refs = diffRefs else { throw ReviewProblem.failed("GitLab is still preparing the changes of this merge request.") }
                let approved = (approvedBy?.nodes ?? []).compactMap { $0?.username }
                var reviewers = (row.reviewers?.nodes ?? []).compactMap(\.self).map { reviewer in
                    PullRequestReviewer(name: reviewer.username, isTeam: false, state: approved.contains(reviewer.username) ? .approved : reviewer.state)
                }
                reviewers += approved.filter { name in !reviewers.contains { $0.name == name } }.map { PullRequestReviewer(name: $0, isTeam: false, state: .approved) }
                let checks = (pipeline?.jobs?.nodes ?? []).compactMap(\.self).map { job in
                    let state: CheckState = switch job.status {
                    case "SUCCESS": .passed
                    case "FAILED": job.allowFailure == true ? .skipped : .failed
                    case "SKIPPED", "MANUAL", "CANCELED": .skipped
                    default: .running
                    }
                    return PullRequestCheck(name: job.name ?? "job", state: state, url: job.webPath.flatMap { URL(string: $0, relativeTo: webUrl)?.absoluteURL })
                }
                let talks = discussions.nodes.compactMap(\.self), threads = talks.compactMap { Self.thread($0, head: refs.headSha) }
                return PullRequestDetails(
                    summary: row.pullRequest(viewer: viewer), body: description ?? "", url: webUrl, additions: diffStatsSummary?.additions ?? 0, deletions: diffStatsSummary?.deletions ?? 0,
                    fileCount: diffStatsSummary?.fileCount ?? 0, headBranch: sourceBranch, baseBranch: targetBranch, headCommit: refs.headSha, baseCommit: refs.baseSha ?? refs.startSha,
                    isOwn: row.author?.username == viewer, checks: checks, reviewers: reviewers,
                    events: talks.flatMap { $0.notes.nodes.compactMap { $0.flatMap(Self.event) } }.sorted { $0.date < $1.date },
                    threads: threads.filter { !$0.isOutdated }, outdatedThreads: threads.filter(\.isOutdated), approvedCommit: approved.contains(viewer) ? refs.headSha : nil, startCommit: refs.startSha,
                    merging: merging(isSquashFixed: isSquashFixed))
            }

            /// GitLab writes down reviews as notes of its own, among many others.
            private static func event(_ note: Discussion.Note) -> PullRequestEvent? {
                var review: ReviewState?
                if note.system {
                    if note.body.hasPrefix("approved this merge request") { review = .approved } else if note.body.hasPrefix("requested changes") { review = .changesRequested } else { return nil }
                }
                let line = note.position.flatMap { position in
                    (position.newPath ?? position.oldPath).map { PullRequestEvent.LineComment(path: $0, line: position.newLine ?? position.oldLine, body: note.body, id: note.id.split(separator: "/").last.flatMap { Int64($0) }) }
                }
                return PullRequestEvent(id: note.id, author: note.author?.username ?? "ghost", date: note.createdAt, body: note.system || line != nil ? "" : note.body, review: review,
                                        comments: note.system ? [] : line.map { [$0] } ?? [])
            }

            private static func thread(_ talk: Discussion, head: String) -> PullRequestThread? {
                let notes = talk.notes.nodes.compactMap(\.self).filter { !$0.system }
                // GitLab moves a position along with every push, until the line itself changes.
                guard let position = notes.first?.position, let path = position.newPath ?? position.oldPath,
                      let line = position.newLine ?? position.oldLine, line > 0 else { return nil }
                let said = notes.compactMap { note in
                    note.id.split(separator: "/").last.flatMap { Int64($0) }.map { PullRequestThread.Comment(id: $0, author: note.author?.username ?? "ghost", date: note.createdAt, body: note.body) }
                }
                guard !said.isEmpty, let id = talk.id.split(separator: "/").last else { return nil }
                return PullRequestThread(id: String(id), spot: CodeSpot(path: path, lines: line...line, isOld: position.newLine == nil), isResolved: talk.resolved, comments: said, isOutdated: position.diffRefs?.headSha != head)
            }
        }
        let currentUser: Person?
        let project: Project?

        static let query = """
        query($path: ID!, $number: String!) {
          currentUser { username }
          project(fullPath: $path) { squashReadOnly mergeRequest(iid: $number) {
            \(Row.fields)
            squashOnMerge userPermissions { canMerge }
            description webUrl diffStatsSummary { additions deletions fileCount } sourceBranch targetBranch diffRefs { baseSha headSha startSha }
            approvedBy(first: 30) { nodes { username } }
            pipeline: headPipeline { jobs(first: 100, retried: false) { nodes { name status allowFailure webPath } } }
            discussions(last: 100) { nodes { id resolved notes(first: 50) { nodes {
              id system author { username } createdAt body position { newLine oldLine newPath oldPath diffRefs { baseSha headSha startSha } } } } } }
          } }
        }
        """
    }

    struct Stats: Decodable {
        struct Project: Decodable { let mergeRequest: Pull? }
        struct Pull: Decodable { let diffStats: [File]? }
        struct File: Decodable { let path: String; let additions, deletions: Int }
        let project: Project?

        static let query = "query($path: ID!, $number: String!) { project(fullPath: $path) { mergeRequest(iid: $number) { diffStats { path additions deletions } } } }"
    }

    struct RequestChanges: Decodable {
        struct Sent: Decodable { let errors: [String] }
        let mergeRequestRequestChanges: Sent?

        static let query = "mutation($path: ID!, $number: String!) { mergeRequestRequestChanges(input: { projectPath: $path, iid: $number }) { errors } }"
    }

    struct File: Decodable {
        let new_path, old_path: String
        let new_file, renamed_file, deleted_file: Bool
    }
}
