import Foundation
import os

/// Asks Bitbucket Cloud with macOS's own `curl` and a token that the user made for VibeDiff: Bitbucket has no command line program with a login.
public struct BitbucketClient: ReviewClient {
    /// Bitbucket can tell who is asked for a review only for one repository at a time.
    private let repositories: [String]
    /// nil: only what is public.
    private let token: String?
    private let curl: ReviewTool
    private static let root = "https://api.bitbucket.org/2.0/"
    private static let viewers = OSAllocatedUnfairLock<[String: BitbucketAnswer.Person]>(initialState: [:])

    public init(repositories: [String], token: String?, environment: [String: String], executable: URL = URL(fileURLWithPath: "/usr/bin/curl")) {
        self.repositories = repositories
        self.token = token
        curl = ReviewTool(service: .bitbucket, executable: executable, environment: environment)
    }

    /// Whose token it is. Throws if it is not valid.
    public func viewer() async throws -> String { try await person().name }

    /// Asked once: it is needed for every list, and the requests of an hour are counted.
    private func person() async throws -> BitbucketAnswer.Person {
        if let token, let known = Self.viewers.withLock({ $0[token] }) { return known }
        let found = try await get("user?fields=uuid,nickname,display_name,account_id", as: BitbucketAnswer.Person.self)
        if let token { Self.viewers.withLock { $0[token] = found } }
        return found
    }

    // MARK: Reading

    public func inbox() async throws -> ReviewInbox {
        let viewer = try await person()
        let mine = "(reviewers.uuid=\"\(viewer.uuid)\" OR author.uuid=\"\(viewer.uuid)\")"
        var open: [PullRequest] = [], asked: Set<PullRequestID> = []
        for repository in repositories {
            let query = ReviewTool.escaped("state=\"OPEN\" AND \(mine)"), fields = ReviewTool.escaped(BitbucketAnswer.Pull.fields.map { "values." + $0 }.joined(separator: ","))
            let page = try await get("\(try Self.path(repository))/pullrequests?q=\(query)&sort=-updated_on&pagelen=50&fields=\(fields)", as: BitbucketAnswer.Page<BitbucketAnswer.Pull>.self)
            for pull in page.values {
                let row = pull.pullRequest(in: repository, viewer: viewer)
                // One comes once for each of its reviewers.
                guard !open.contains(where: { $0.id == row.id }) else { continue }
                open.append(row)
                if pull.author?.uuid != viewer.uuid { asked.insert(row.id) }
            }
        }
        func newest(_ pulls: [PullRequest]) -> [PullRequest] { pulls.sorted { $0.updated > $1.updated } }
        return ReviewInbox(viewer: viewer.name,
                           groups: [.waiting: newest(open.filter { asked.contains($0.id) && $0.ownReview == nil }), .reviewing: newest(open.filter { asked.contains($0.id) && $0.ownReview != nil }),
                                    .own: newest(open.filter { !asked.contains($0.id) })],
                           warning: nil)
    }

    public func details(of id: PullRequestID) async throws -> PullRequestDetails {
        let path = try Self.path(id)
        let viewer = token == nil ? nil : try await person()
        async let pull = get("\(path)?fields=\(ReviewTool.escaped((BitbucketAnswer.Pull.fields + BitbucketAnswer.Pull.more).joined(separator: ",")))", as: BitbucketAnswer.Pull.self)
        async let comments = get("\(path)/comments?pagelen=100&sort=-created_on", as: BitbucketAnswer.Page<BitbucketAnswer.Comment>.self)
        async let statuses = get("\(path)/statuses?pagelen=100", as: BitbucketAnswer.Page<BitbucketAnswer.Status>.self)
        return try await pull.details(of: id, viewer: viewer, comments: comments.values.reversed(), statuses: statuses.values)
    }

    public func files(of pull: PullRequestDetails) async throws -> [PullRequestFile] {
        async let base = get("\(try Self.path(pull.id.repository))/merge-base/\(pull.headCommit)..\(pull.baseCommit)?fields=hash", as: BitbucketAnswer.Commit.self)
        var files: [BitbucketAnswer.File] = [], next: String? = "\(try Self.path(pull.id))/diffstat?pagelen=100"
        while let address = next, files.count < 2000 {
            let page = try await get(address, as: BitbucketAnswer.Page<BitbucketAnswer.File>.self)
            files += page.values
            // The token goes nowhere else.
            next = page.next.flatMap { $0.hasPrefix(Self.root) ? String($0.dropFirst(Self.root.count)) : nil }
        }
        let revision = FileRevision(commit: pull.headCommit, parent: try await base.hash, pullRequest: pull.id)
        return files.compactMap { file in
            guard let path = file.new?.path ?? file.old?.path else { return nil }
            let status: ChangedFile.Status = file.old == nil ? .added : file.new == nil ? .deleted : file.old?.path != path ? .renamed : .modified
            return PullRequestFile(file: ChangedFile(path: path, oldPath: status == .renamed ? file.old?.path : nil, status: status, revision: revision),
                                   additions: file.lines_added ?? 0, deletions: file.lines_removed ?? 0)
        }
    }

    public func content(of path: String, at commit: String, in id: PullRequestID) async throws -> FileContent {
        FileContent.decode(try await run("\(try Self.path(id.repository))/src/\(ReviewTool.escaped(commit))/\(ReviewTool.escaped(path: path))", limit: FileContent.sizeLimit))
    }

    // MARK: Writing

    /// Bitbucket does not take a commit along with an approval.
    public func send(_ answer: ReviewAnswer, _ body: String, to id: PullRequestID, commit: String) async throws {
        let path = try Self.path(id)
        if answer == .comment { return try await post(["content": ["raw": body]], to: "\(path)/comments") }
        try await post(nil, to: "\(path)/\(answer == .approve ? "approve" : "request-changes")")
        guard !body.isEmpty else { return }
        do { try await post(["content": ["raw": body]], to: "\(path)/comments") } catch {
            throw ReviewProblem.failed("Your review was sent, but not the text with it. \((error as? ReviewProblem)?.text ?? error.localizedDescription)")
        }
    }

    public func comment(_ body: String, on place: CommentPlace, of pull: PullRequestDetails) async throws {
        let side = place.spot.isOld ? "from" : "to", lines = place.spot.lines
        var inline: [String: any Sendable] = ["path": place.spot.path, side: lines.upperBound]
        if lines.count > 1 { inline["start_\(side)"] = lines.lowerBound }
        try await post(["content": ["raw": body], "inline": inline], to: "\(try Self.path(pull.id))/comments")
    }

    public func reply(_ body: String, to thread: PullRequestThread, of id: PullRequestID) async throws {
        try await post(["content": ["raw": body], "parent": ["id": thread.comments[0].id]], to: "\(try Self.path(id))/comments")
    }

    public func resolve(_ thread: PullRequestThread, _ isResolved: Bool, of id: PullRequestID) async throws {
        _ = try await run("\(try Self.path(id))/comments/\(ReviewTool.escaped(thread.id))/resolve", method: isResolved ? "POST" : "DELETE")
    }

    private struct Known: Decodable { let author: BitbucketAnswer.Person?; let reviewers: [BitbucketAnswer.Person]? }
    private struct Present: Decodable { let title: String; let description: String?; let reviewers: [BitbucketAnswer.Person]? }

    /// Those who took part in the latest pull requests: the list of all members wants a token that may do more.
    public func candidates(for pull: PullRequestDetails) async throws -> [ReviewerCandidate] {
        let fields = ReviewTool.escaped(["author", "reviewers"].flatMap { part in ["uuid", "nickname", "display_name", "account_id"].map { "values.\(part).\($0)" } }.joined(separator: ","))
        let page = try await get("\(try Self.path(pull.id.repository))/pullrequests?state=OPEN&state=MERGED&sort=-updated_on&pagelen=50&fields=\(fields)", as: BitbucketAnswer.Page<Known>.self)
        var known: Set<String> = []
        return page.values.flatMap { [$0.author].compactMap(\.self) + ($0.reviewers ?? []) }.filter { known.insert($0.uuid).inserted }
            .map { ReviewerCandidate(name: $0.name, detail: $0.display_name ?? "", key: $0.uuid) }
    }

    /// Bitbucket takes the whole list, and what is not sent along may be emptied.
    public func request(_ people: [ReviewerCandidate], for pull: PullRequestDetails) async throws {
        let path = try Self.path(pull.id)
        let present = try await get("\(path)?fields=\(ReviewTool.escaped("title,description,reviewers.uuid"))", as: Present.self)
        let wanted = (present.reviewers ?? []).map(\.uuid), added = people.map(\.key).filter { !wanted.contains($0) }
        let fields: [String: any Sendable] = ["title": present.title, "description": present.description ?? "", "reviewers": (wanted + added).map { ["uuid": $0] }]
        _ = try await run(path, method: "PUT", input: JSONSerialization.data(withJSONObject: fields))
    }

    /// Bitbucket takes no commit, so the caller has looked for a later one just before.
    public func merge(_ pull: PullRequestDetails, by method: MergeMethod) async throws {
        try await post(["type": "pullrequest_merge_parameters", "merge_strategy": method.rawValue], to: "\(try Self.path(pull.id))/merge")
    }

    private func post(_ fields: [String: any Sendable]?, to path: String) async throws {
        _ = try await run(path, input: fields.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data())
    }

    // MARK: Running curl

    private static func path(_ repository: String) throws -> String {
        let parts = try ReviewTool.parts(repository)
        guard parts.count == 2 else { throw ReviewTool.noRepository(repository) }
        return "repositories/\(parts[0])/\(parts[1])"
    }

    private static func path(_ id: PullRequestID) throws -> String { "\(try path(id.repository))/pullrequests/\(id.number)" }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        let output = try await run(path)
        do { return try BitbucketAnswer.decoder.decode(T.self, from: output) } catch {
            throw ReviewProblem.failed("Bitbucket gave an answer that VibeDiff cannot read. (\(error))")
        }
    }

    private func run(_ path: String, method: String? = nil, input: Data? = nil, limit: Int = .max) async throws -> Data {
        if let token { guard Self.isToken(token) else { throw ReviewProblem.notLoggedIn(.bitbucket) } }
        // curl leaves this one out when it is sent on to another host, unlike a header.
        let secret = token.map { "oauth2-bearer = \"\($0)\"\n" } ?? ""
        let (output, status, errors) = try await curl.run(input: input, secret: secret, limit: limit) { file in
            // The user's .curlrc could print more, or send it elsewhere.
            ["--disable", "--silent", "--show-error", "--location", "--proto", "=https", "--max-time", "35", "--config", "-", "--write-out", "%{stderr}\\n%{http_code}"]
                + (method.map { ["--request", $0] } ?? []) + (file.map { ["--header", "Content-Type: application/json", "--data-binary", "@\($0.path)"] } ?? []) + [Self.root + path]
        }
        guard let status else { return output }
        guard status == 0 else { throw ReviewProblem.offline(.bitbucket) }
        let code = errors.split(separator: "\n").last.flatMap { Int($0) } ?? 0
        guard !(200..<300).contains(code) else { return output }
        throw Self.problem(code, output)
    }

    /// It is written into a line of curl's settings.
    public static func isToken(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9_=+\/.~-]{8,2000}/) != nil }

    static func problem(_ code: Int, _ output: Data) -> ReviewProblem {
        if code == 401 { return .notLoggedIn(.bitbucket) }
        if code == 429 { return .failed("Bitbucket takes no more requests for now. It allows a certain number per hour.") }
        let error = (try? JSONDecoder().decode(BitbucketAnswer.Failure.self, from: output))?.error
        let missing = (error?.detail?.required ?? []).filter { !(error?.detail?.granted ?? []).contains($0) }
        let text = error?.message ?? "Bitbucket answered with HTTP \(code)."
        return .failed(missing.isEmpty ? text : "\(text) The token needs \(missing.joined(separator: ", ")).")
    }
}

// MARK: What Bitbucket answers

enum BitbucketAnswer {
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            // With six digits of a second, which the usual strategy does not read.
            guard let date = try? Date(text.replacing(/\.\d+/, with: ""), strategy: .iso8601) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no date: \(text)"))
            }
            return date
        }
        return decoder
    }

    struct Failure: Decodable {
        struct Detail: Decodable {
            let required, granted: [String]?

            /// Often only a text.
            init(from decoder: any Decoder) throws {
                let values = try? decoder.container(keyedBy: CodingKeys.self)
                required = try? values?.decodeIfPresent([String].self, forKey: .required)
                granted = try? values?.decodeIfPresent([String].self, forKey: .granted)
            }
            enum CodingKeys: CodingKey { case required, granted }
        }
        struct Reason: Decodable { let message: String?; let detail: Detail? }
        let error: Reason
    }

    struct Page<T: Decodable>: Decodable { let values: [T]; let next: String? }
    struct Commit: Decodable { let hash: String }
    struct Text: Decodable { let raw: String? }

    struct Person: Decodable, Sendable {
        let uuid: String
        let nickname, display_name, account_id: String?
        var name: String { nickname ?? display_name ?? "ghost" }
    }

    struct Pull: Decodable {
        struct Place: Decodable {
            struct Branch: Decodable { let name: String; let merge_strategies: [String]?; let default_merge_strategy: String? }
            let branch: Branch?
            let commit: Commit?
        }
        struct Participant: Decodable { let user: Person?; let role, state: String?; let participated_on: Date? }
        struct Links: Decodable {
            struct Link: Decodable { let href: URL }
            let html: Link
        }

        let id: Int
        let title, state: String
        let draft: Bool?
        let updated_on: Date
        let author, closed_by: Person?
        let reviewers: [Person]?
        let participants: [Participant]?
        let source, destination: Place?
        let summary: Text?
        let links: Links?

        private static let person = ["uuid", "nickname", "display_name", "account_id"]
        static let fields = ["id", "title", "state", "draft", "updated_on"] + person.map { "author." + $0 } + person.map { "closed_by." + $0 } + person.map { "reviewers." + $0 }
            + person.map { "participants.user." + $0 } + ["participants.role", "participants.state", "participants.participated_on"]
        static let more = ["source.branch.name", "source.commit.hash", "destination.branch.name", "destination.branch.merge_strategies", "destination.branch.default_merge_strategy", "destination.commit.hash", "summary.raw", "links.html.href"]

        private static func review(_ state: String?) -> ReviewState? { state == "approved" ? .approved : state == "changes_requested" ? .changesRequested : nil }

        func pullRequest(in repository: String, viewer: Person?) -> PullRequest {
            let states = (participants ?? []).map(\.state), asked = (reviewers ?? []).map { reviewer in participants?.first { $0.user?.uuid == reviewer.uuid }?.state }
            return PullRequest(id: .init(repository: repository, number: id, service: .bitbucket), title: title,
                               state: state == "MERGED" ? .merged : state != "OPEN" ? .closed : draft == true ? .draft : .open, author: author?.name ?? "ghost", updated: updated_on,
                               mergedBy: closed_by?.name, checks: nil, decision: states.contains("changes_requested") ? .changesRequested : !asked.isEmpty && asked.allSatisfy { $0 == "approved" } ? .approved : nil,
                               canMerge: false, ownReview: viewer.flatMap { viewer in participants?.first { $0.user?.uuid == viewer.uuid } }.flatMap { Self.review($0.state) })
        }

        /// Bitbucket does not say beforehand whether it can be merged, or by whom.
        private var merging: MergeOptions? {
            guard state == "OPEN", let branch = destination?.branch else { return nil }
            return MergeOptions((branch.merge_strategies ?? []).compactMap(MergeMethod.init), usual: branch.default_merge_strategy.flatMap(MergeMethod.init), blocker: draft == true ? "It is a draft" : nil)
        }

        func details(of id: PullRequestID, viewer: Person?, comments: [Comment], statuses: [Status]) throws -> PullRequestDetails {
            guard let head = source?.commit?.hash, let base = destination?.commit?.hash, let url = links?.html.href else { throw ReviewProblem.failed("This pull request cannot be read.") }
            let summary = pullRequest(in: id.repository, viewer: viewer), people = participants ?? []
            // The raw text names people only by their account.
            let names = Dictionary((([author] + (reviewers ?? []) + people.map(\.user) + comments.map(\.user)).compactMap(\.self)).compactMap { person in person.account_id.map { ($0, person.name) } }) { first, _ in first }
            func text(_ raw: String?) -> String { (raw ?? "").replacing(/@\{([^}]+)\}/) { "@" + (names[String($0.1)] ?? "someone") } }
            let asked = (reviewers ?? []).map { reviewer in PullRequestReviewer(name: reviewer.name, isTeam: false, state: Self.review(people.first { $0.user?.uuid == reviewer.uuid }?.state)) }
            let others = people.filter { person in Self.review(person.state) != nil && reviewers?.contains { $0.uuid == person.user?.uuid } != true }
                .map { PullRequestReviewer(name: $0.user?.name ?? "ghost", isTeam: false, state: Self.review($0.state)) }
            let shown = comments.filter { $0.deleted != true && $0.pending != true }
            let said = shown.map { comment in
                let line = comment.inline.map { PullRequestEvent.LineComment(path: $0.path, line: $0.outdated == true ? nil : $0.to ?? $0.from, body: text(comment.content?.raw), id: comment.id) }
                return PullRequestEvent(id: String(comment.id), author: comment.user?.name ?? "ghost", date: comment.created_on, body: line == nil ? text(comment.content?.raw) : "", review: nil, comments: line.map { [$0] } ?? [])
            }
            let reviewed = people.compactMap { person in
                Self.review(person.state).flatMap { state in person.participated_on.map {
                    PullRequestEvent(id: "review-\(person.user?.uuid ?? "")", author: person.user?.name ?? "ghost", date: $0, body: "", review: state, comments: [])
                } }
            }
            let parents = Dictionary(comments.compactMap { comment in comment.parent.map { (comment.id, $0.id) } }) { first, _ in first }
            func root(_ id: Int64) -> Int64 {
                var id = id
                for _ in comments { if let parent = parents[id] { id = parent } else { break } }
                return id
            }
            let threads = Dictionary(grouping: shown) { root($0.id) }.compactMap { id, answers -> PullRequestThread? in
                let first = comments.first { $0.id == id } ?? answers[0]
                guard let inline = first.inline, let line = inline.to ?? inline.from, line > 0 else { return nil }
                let start = (inline.to == nil ? inline.start_from : inline.start_to).map { min(max(1, $0), line) } ?? line
                return PullRequestThread(id: String(id), spot: CodeSpot(path: inline.path, lines: start...line, isOld: inline.to == nil), isResolved: first.resolution != nil,
                                         comments: answers.map { .init(id: $0.id, author: $0.user?.name ?? "ghost", date: $0.created_on, body: text($0.content?.raw)) }, isOutdated: inline.outdated == true)
            }
            let ordered = threads.sorted { $0.comments[0].id < $1.comments[0].id }
            return PullRequestDetails(
                summary: summary, body: text(self.summary?.raw), url: url, additions: 0, deletions: 0, fileCount: 0, headBranch: source?.branch?.name ?? "", baseBranch: destination?.branch?.name ?? "",
                headCommit: head, baseCommit: base, isOwn: viewer != nil && author?.uuid == viewer?.uuid, checks: statuses.map(\.check), reviewers: asked + others,
                events: (said + reviewed).sorted { $0.date < $1.date }, threads: ordered.filter { !$0.isOutdated }, outdatedThreads: ordered.filter(\.isOutdated), approvedCommit: summary.ownReview == .approved ? head : nil, merging: viewer == nil ? nil : merging)
        }
    }

    struct Comment: Decodable {
        struct Parent: Decodable { let id: Int64 }
        struct Inline: Decodable { let path: String; let from, to, start_from, start_to: Int?; let outdated: Bool? }
        struct Resolution: Decodable {}
        let id: Int64
        let created_on: Date
        let content: Text?
        let user: Person?
        let deleted, pending: Bool?
        let parent: Parent?
        let inline: Inline?
        let resolution: Resolution?
    }

    struct Status: Decodable {
        let name, key, state: String?
        let url: String?

        var check: PullRequestCheck {
            let result: CheckState = switch state {
            case "SUCCESSFUL": .passed
            case "INPROGRESS": .running
            case "STOPPED": .skipped
            default: .failed
            }
            return PullRequestCheck(name: name ?? key ?? "build", state: result, url: url.flatMap(URL.init))
        }
    }

    struct File: Decodable {
        struct Side: Decodable { let path: String }
        let old, new: Side?
        let lines_added, lines_removed: Int?
    }
}
