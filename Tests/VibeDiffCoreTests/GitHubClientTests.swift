import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite(.serialized) struct GitHubClientTests {
    private let id = PullRequestID(repository: "shop/coffee", number: 12)

    private func client(_ fake: FakeGitHub) throws -> GitHubClient { try #require(GitHubClient(environment: fake.environment)) }

    @Test func withoutGh() { #expect(GitHubClient(environment: ["PATH": "/var/empty"]) == nil) }

    @Test func theInbox() async throws {
        let fake = try FakeGitHub()
        try fake.answerInbox(
            waiting: [FakeGitHub.pull(12, "Coupons"), FakeGitHub.pull(3, "My own", author: "linh")],
            reviewing: [FakeGitHub.pull(9, "Menu", ["viewerLatestReview": ["state": "COMMENTED"], "statusCheckRollup": ["state": "FAILURE"], "isDraft": true])],
            own: [FakeGitHub.pull(4, "Prices", author: "linh", ["reviewDecision": "APPROVED", "mergeStateStatus": "CLEAN", "statusCheckRollup": NSNull(), "author": NSNull()])])
        let inbox = try await client(fake).inbox()
        #expect(inbox.viewer == "linh" && inbox[.waiting].map(\.id.number) == [12] && inbox.warning == nil)
        #expect(inbox[.waiting][0].checks == .passed && inbox[.waiting][0].state == .open)
        #expect(inbox[.reviewing][0].ownReview == .commented && inbox[.reviewing][0].checks == .failed && inbox[.reviewing][0].state == .draft)
        #expect(inbox[.own][0].decision == .approved && inbox[.own][0].canMerge && inbox[.own][0].checks == nil && inbox[.own][0].author == "ghost")
    }

    @Test func resolvesAThread() async throws {
        let fake = try FakeGitHub(), thread = PullRequestThread(id: "T", spot: CodeSpot(path: "a.ts", lines: 1...1, isOld: false), isResolved: false, comments: [])
        try fake.answer("resolveReviewThread", FakeGitHub.json(["data": ["sent": ["thread": ["isResolved": true]]]]))
        try await client(fake).resolve(thread, true, of: PullRequestID(repository: "shop/coffee", number: 1))
        #expect(fake.calls("resolveReviewThread").count == 1)
        // It answers, but nothing changed.
        await #expect(throws: ReviewProblem.self) { try await client(fake).resolve(thread, false, of: PullRequestID(repository: "shop/coffee", number: 1)) }
    }

    @Test func theLinesOfAThreadAreTheEndOfItsHunk() {
        let lines = PullRequestThread.lines(ofHunk: "@@ -10,4 +20,4 @@ func x\n a\n b\n-c\n+C\n d\n\\ No newline at end of file")
        #expect(lines.map(\.number) == [21, 12, 22, 23] && lines.map(\.kind) == [.unchanged, .removed, .added, .unchanged] && lines.map(\.text) == ["b", "c", "C", "d"])
        #expect(PullRequestThread.lines(ofHunk: "nothing").isEmpty)
    }

    @Test func onlyTheRepositoriesOfAProject() async throws {
        let fake = try FakeGitHub()
        try fake.answerInbox()
        _ = try await #require(GitHubClient(repositories: ["mai/coffee", "shop/coffee"], environment: fake.environment)).inbox()
        #expect(fake.calls(#"archived:false repo:mai\/coffee repo:shop\/coffee review-requested:@me"#).count == 1)
        // Nothing but a name becomes part of the question.
        await #expect(throws: ReviewProblem.self) { try await #require(GitHubClient(repositories: ["shop/coffee\" x"], environment: fake.environment)).inbox() }
        #expect(fake.calls.count == 1)
    }

    @Test func aPartIsKeptBack() async throws {
        let fake = try FakeGitHub()
        let answer: [String: Any] = ["data": ["viewer": ["login": "linh"], "waiting": ["nodes": [NSNull(), FakeGitHub.pull(12, "Coupons")]], "reviewing": ["nodes": []], "own": ["nodes": []]],
                                     "errors": [["message": "Resource protected by organization SAML enforcement."]]]
        try fake.answer("graphql", FakeGitHub.json(answer), errors: "gh: Resource protected", status: 1)
        let inbox = try await client(fake).inbox()
        #expect(inbox[.waiting].count == 1 && inbox.warning?.contains("SAML") == true)
    }

    @Test func theDetails() async throws {
        let fake = try FakeGitHub()
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons", ["viewerLatestReview": ["state": "APPROVED", "commit": ["oid": "old"]]]), [
            "rollup": ["contexts": ["nodes": [["name": "test", "status": "COMPLETED", "conclusion": "SUCCESS", "detailsUrl": "https://example.com/1"], ["name": "lint", "status": "IN_PROGRESS", "conclusion": NSNull()],
                                                ["context": "deploy", "state": "FAILURE"], ["name": "docs", "status": "COMPLETED", "conclusion": "SKIPPED"]]]],
            "reviewRequests": ["nodes": [["requestedReviewer": NSNull()], ["requestedReviewer": ["login": "linh"]], ["requestedReviewer": ["name": "Baristas"]]]],
            "latestReviews": ["nodes": [["state": "APPROVED", "author": ["login": "linh"]], ["state": "CHANGES_REQUESTED", "author": ["login": "an"]], ["state": "COMMENTED", "author": ["login": "mai"]]]],
            "reviewThreads": ["nodes": [
                ["id": "t1", "path": "a.ts", "diffSide": "LEFT", "isResolved": true, "line": 4, "startLine": 2, "comments": ["nodes": [["fullDatabaseId": "4809728853", "author": NSNull(), "body": "Why?", "createdAt": "2026-12-20T09:00:00Z"]]]],
                ["id": "t2", "path": "a.ts", "diffSide": "RIGHT", "isResolved": false, "line": NSNull(), "startLine": NSNull(), "comments": ["nodes": [["fullDatabaseId": "2", "author": NSNull(), "body": "Old", "createdAt": "2026-12-20T09:00:00Z"]]]],
            ]],
            "comments": ["nodes": [["id": "c1", "author": ["login": "an"], "body": "Nice", "createdAt": "2026-12-20T09:00:00Z"]]],
            "reviews": ["nodes": [
                ["id": "r1", "author": ["login": "an"], "state": "CHANGES_REQUESTED", "body": "", "submittedAt": "2026-12-20T08:30:00Z", "comments": ["nodes": [["path": "a.ts", "line": 4, "body": "Why?"], ["path": "b.ts", "line": NSNull(), "body": "Old"]]]],
                ["id": "r2", "author": ["login": "an"], "state": "COMMENTED", "body": "", "submittedAt": "2026-12-20T08:40:00Z", "comments": ["nodes": []]],
                ["id": "r3", "author": ["login": "linh"], "state": "PENDING", "body": "Draft", "submittedAt": NSNull(), "comments": ["nodes": []]],
            ]],
        ]))
        let details = try await client(fake).details(of: id)
        // An old thread has no line any more.
        #expect(details.threads.map(\.spot) == [CodeSpot(path: "a.ts", lines: 2...4, isOld: true)] && details.threads[0].isResolved)
        #expect(details.threads[0].comments.map(\.id) == [4_809_728_853] && details.threads[0].comments[0].author == "ghost")
        #expect(details.checks.map(\.state) == [.passed, .running, .failed, .skipped] && details.checks[0].url?.host() == "example.com")
        // Asked again, so the approval of before does not count.
        #expect(details.reviewers == [.init(name: "an", isTeam: false, state: .changesRequested), .init(name: "linh", isTeam: false, state: nil), .init(name: "Baristas", isTeam: true, state: nil)])
        #expect(details.events.map(\.id) == ["r1", "c1"] && details.events[0].comments.map(\.line) == [4, nil])
        #expect(details.approvedCommit == "old" && !details.isApprovedByViewer && details.headBranch == "coupon")
    }

    @Test func asksPeopleForAReview() async throws {
        let fake = try FakeGitHub()
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons")))
        try fake.answer("/assignees?", "an\nlinh\n")
        try fake.answer("/requested_reviewers", "{}")
        let client = try client(fake), pull = try await client.details(of: id), people = try await client.candidates(for: pull)
        #expect(people == [.init(name: "an"), .init(name: "linh")])
        try await client.request(people, for: pull)
        #expect(fake.calls.last?.contains("api repos/shop/coffee/pulls/12/requested_reviewers --method POST") == true && fake.calls.last?.contains(#"{"reviewers":["an","linh"]}"#) == true)
    }

    @Test func asksTeamsByTheirSlug() async throws {
        let fake = try FakeGitHub()
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons")))
        try fake.answer("/assignees?", "an\n")
        try fake.answerTeams([("dev-front-end", "Dev Front End", ["shop/coffee-beans", "Shop/Coffee"]), ("bakers", "Bakers", ["shop/coffee-beans"])])
        try fake.answer("/requested_reviewers", "{}")
        let client = try client(fake), pull = try await client.details(of: id), found = try await client.candidates(for: pull)
        #expect(found == [.init(name: "dev-front-end", detail: "Dev Front End", key: "dev-front-end", isTeam: true), .init(name: "an")])
        try await client.request(found, for: pull)
        let call = try #require(fake.calls.last)
        #expect(call.contains(#""team_reviewers":["dev-front-end"]"#) && call.contains(#""reviewers":["an"]"#))
        try await client.request(Array(found.prefix(1)), for: pull)
        #expect(fake.calls.last?.contains(#"{"team_reviewers":["dev-front-end"]}"#) == true)
    }

    @Test func withoutTeamsThereArePeople() async throws {
        let fake = try FakeGitHub()
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons")))
        try fake.answer("/assignees?", "an\n")
        try fake.answer("teams(first", #"{"data":{"organization":null},"errors":[{"message":"Could not resolve to an Organization"}]}"#, errors: "gh: Could not resolve to an Organization", status: 1)
        let client = try client(fake), pull = try await client.details(of: id)
        #expect(try await client.candidates(for: pull) == [.init(name: "an")])
    }

    @Test func howItCanBeMerged() async throws {
        let fake = try FakeGitHub(), client = try client(fake)
        func options(_ more: [String: Any] = ["mergeStateStatus": "CLEAN"], _ repository: [String: Any] = FakeGitHub.merging()) async throws -> MergeOptions? {
            try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons", more)), repository: repository)
            return try await client.details(of: id).merging
        }
        // What the repository or the user does usually comes first.
        #expect(try await options() == MergeOptions([.squash, .merge, .rebaseFastForward], usual: nil, blocker: nil))
        #expect(try await options(["mergeStateStatus": "UNSTABLE"], FakeGitHub.merging(["squash"], usual: "MERGE")) == MergeOptions([.squash], usual: nil, blocker: nil))
        #expect(try await options(["mergeStateStatus": "DIRTY"])?.blocker == "Conflicts with main")
        #expect(try await options(["reviewDecision": "REVIEW_REQUIRED"])?.blocker == "Needs an approval")
        #expect(try await options(["mergeStateStatus": "UNKNOWN"])?.blocker == "GitHub is still checking")
        #expect(try await options(["mergeStateStatus": "CLEAN", "isMergeQueueEnabled": true])?.blocker == "main has a merge queue")
        // Not for everybody, and only once.
        #expect(try await options(["mergeStateStatus": "CLEAN"], FakeGitHub.merging(permission: "READ")) == nil)
        #expect(try await options(["state": "MERGED"]) == nil)
        #expect(try await options(["mergeStateStatus": "CLEAN"], [:]) == nil)
    }

    @Test func merging() async throws {
        let fake = try FakeGitHub(), client = try client(fake)
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons")), repository: FakeGitHub.merging())
        try fake.answer("/pulls/12/merge", "{}")
        let pull = try await client.details(of: id)
        for (method, name) in [(MergeMethod.merge, "merge"), (.squash, "squash"), (.rebaseFastForward, "rebase")] {
            try await client.merge(pull, by: method)
            let call = try #require(fake.calls.last)
            #expect(call.contains("api repos/shop/coffee/pulls/12/merge --method PUT") && call.contains("\"merge_method\":\"\(name)\"") && call.contains(pull.headCommit))
        }
    }

    @Test func filesAndTheirDiffs() async throws {
        let fake = try FakeGitHub()
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons")))
        try fake.answer("/pulls/12/files", """
        {"filename":"src/[id]/cart page.ts","previous_filename":"src/cart.ts","status":"renamed","additions":1,"deletions":1}
        {"filename":"new.ts","previous_filename":null,"status":"added","additions":2,"deletions":0}
        {"filename":"gone.ts","status":"removed","additions":0,"deletions":1}
        {"filename":"logo.png","status":"modified","additions":0,"deletions":0}
        """)
        let base = String(repeating: "c", count: 40), head = String(repeating: "a", count: 40)
        try fake.answer("/compare/", base + "\n")
        try fake.answer("contents/src/cart.ts?ref=\(base)", "one\ntwo\nthree\n")
        try fake.answer("contents/src/%5Bid%5D/cart%20page.ts?ref=\(head)", "one\n2\nthree\n")
        try fake.answer("contents/new.ts?ref=\(head)", "a\nb\n")
        try fake.answer("contents/gone.ts?ref=\(base)", "a\n")
        try fake.answer("contents/logo.png", "a\u{0}b")
        let client = try client(fake)
        let files = try await client.files(of: try await client.details(of: id))
        #expect(files.map(\.file.status) == [.renamed, .added, .deleted, .modified] && files[0].file.oldPath == "src/cart.ts" && files[1].additions == 2)
        #expect(files[0].file.revision == FileRevision(commit: head, parent: base, pullRequest: id) && files[0].file.revision?.label == "#12")
        func hunks(_ index: Int) async throws -> [Hunk]? { if case .diff(let diff) = try await client.load(files[index].file) { diff.hunks } else { nil } }
        #expect(try await hunks(0) == [Hunk(old: 1..<2, new: 1..<2)])
        #expect(try await hunks(1) == [Hunk(old: 0..<0, new: 0..<2)])
        #expect(try await hunks(2) == [Hunk(old: 0..<1, new: 0..<0)])
        #expect(try await client.load(files[3].file) == .message("Binary file"))
        #expect(fake.calls("new.ts?ref=\(base)").isEmpty && fake.calls("gone.ts?ref=\(head)").isEmpty)
    }

    @Test func whatIsSent() async throws {
        let fake = try FakeGitHub()
        try fake.answer("--method POST", "{}")
        let client = try client(fake)
        try await client.send(.approve, "", to: id, commit: "abc")
        try await client.send(.requestChanges, "Say \"why\"", to: id, commit: "abc")
        try await client.send(.comment, "Thanks", to: id, commit: "abc")
        func sent(_ index: Int) throws -> [String: String]? { try JSONSerialization.jsonObject(with: Data(fake.calls[index].split(separator: " <<< ", maxSplits: 1)[1].utf8)) as? [String: String] }
        #expect(fake.calls.count == 3 && fake.calls[0].contains("repos/shop/coffee/pulls/12/reviews --method POST"))
        #expect(try sent(0) == ["commit_id": "abc", "event": "APPROVE"])
        #expect(try sent(1) == ["commit_id": "abc", "event": "REQUEST_CHANGES", "body": "Say \"why\""])
        #expect(try sent(2) == ["body": "Thanks"] && fake.calls[2].contains("repos/shop/coffee/issues/12/comments"))
        try fake.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons"), ["headRefOid": "abc"]))
        let pull = try await client.details(of: id), line = CodeLine(kind: .added, old: 1, new: 1)
        func place(_ path: String, _ lines: ClosedRange<Int>, isOld: Bool) -> CommentPlace { CommentPlace(spot: CodeSpot(path: path, lines: lines, isOld: isOld), oldPath: path, first: line, last: line) }
        try await client.comment("Why?", on: place("src/a b.ts", 4...4, isOld: true), of: pull)
        try await client.comment("All", on: place("a.ts", 2...5, isOld: false), of: pull)
        let said = PullRequestThread.Comment(id: 4_809_728_853, author: "an", date: .now, body: "Why?")
        try await client.reply("Because", to: PullRequestThread(id: "t", spot: place("a.ts", 2...5, isOld: false).spot, isResolved: false, comments: [said]), of: id)
        func object(_ index: Int) throws -> NSDictionary? { try JSONSerialization.jsonObject(with: Data(fake.calls[index + 1].split(separator: " <<< ", maxSplits: 1)[1].utf8)) as? NSDictionary }
        #expect(try object(3) == ["body": "Why?", "commit_id": "abc", "path": "src/a b.ts", "line": 4, "side": "LEFT"])
        #expect(try object(4) == ["body": "All", "commit_id": "abc", "path": "a.ts", "line": 5, "side": "RIGHT", "start_line": 2, "start_side": "RIGHT"])
        #expect(try object(5) == ["body": "Because"] && fake.calls[6].contains("repos/shop/coffee/pulls/12/comments/4809728853/replies"))
        // The words are not among the arguments, which every program can read.
        #expect(!fake.calls[2].split(separator: " <<< ")[0].contains("Thanks"))
    }

    @Test(arguments: ["shop", "shop/coffee/x", "../coffee", "shop/..", "shop/co?fee", "shop/", "shop/a b", "shöp/a"]) func onlyNamesGoIntoAPath(repository: String) async throws {
        let fake = try FakeGitHub()
        await #expect(throws: ReviewProblem.self) { try await client(fake).send(.approve, "", to: .init(repository: repository, number: 1), commit: "a") }
        #expect(fake.calls.isEmpty)
    }

    @Test func problems() async throws {
        let fake = try FakeGitHub()
        func problem(_ errors: String, _ status: Int) async throws -> ReviewProblem? {
            try fake.answer("graphql", "", errors: errors, status: status)
            do { _ = try await client(fake).inbox(); return nil } catch { return error as? ReviewProblem }
        }
        #expect(try await problem("To get started with GitHub CLI, please run:  gh auth login", 4) == .notLoggedIn(.gitHub))
        #expect(try await problem("gh: Bad credentials (HTTP 401)", 1) == .notLoggedIn(.gitHub))
        #expect(try await problem("error connecting to api.github.com\ncheck your internet connection", 1) == .offline(.gitHub))
        #expect(try await problem("gh: API rate limit exceeded (HTTP 403)\n", 1) == .failed("API rate limit exceeded (HTTP 403)"))
        try fake.answer("graphql", #"{"data":{"repository":{"pullRequest":null}},"errors":[{"message":"Could not resolve to a PullRequest"}]}"#, status: 1)
        await #expect(throws: ReviewProblem.failed("Could not resolve to a PullRequest")) { try await client(fake).details(of: id) }
    }
}
