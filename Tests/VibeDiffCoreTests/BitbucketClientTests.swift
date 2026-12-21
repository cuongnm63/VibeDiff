import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite struct BitbucketClientTests {
    private let id = PullRequestID(repository: "shop/coffee", number: 12, service: .bitbucket)
    /// Its own in every test, because the client remembers whose it is.
    private let token = "ATATT" + UUID().uuidString

    private func fake() throws -> FakeGitHub {
        let fake = try FakeGitHub("curl")
        try fake.answerHTTP("/2.0/user?", FakeGitHub.json(FakeBitbucket.person("linh")))
        return fake
    }

    private func client(_ fake: FakeGitHub, _ repositories: [String] = ["shop/coffee"]) -> BitbucketClient {
        BitbucketClient(repositories: repositories, token: token, environment: fake.environment, executable: fake.executable)
    }

    @Test func theInbox() async throws {
        let fake = try fake()
        let twice = FakeBitbucket.pull(1, "New", reviewers: ["linh": nil, "an": "approved"])
        try fake.answerHTTP("shop/coffee/pullrequests?q=state%3D%22OPEN%22", FakeBitbucket.page([
            twice, twice, FakeBitbucket.pull(2, "Seen", reviewers: ["linh": "changes_requested"]), FakeBitbucket.pull(3, "Mine", author: "linh", reviewers: ["an": nil])]))
        try fake.answerHTTP("mai/coffee/pullrequests?q=state%3D%22OPEN%22", FakeBitbucket.page([FakeBitbucket.pull(1, "There", ["updated_on": "2026-12-20T10:00:00+00:00", "draft": true])]))
        let inbox = try await client(fake, ["shop/coffee", "mai/coffee"]).inbox()
        #expect(inbox.viewer == "linh" && inbox[.waiting].map(\.title) == ["There", "New"] && inbox[.waiting].map(\.state) == [.draft, .open])
        #expect(inbox[.reviewing].map(\.ownReview) == [.changesRequested] && inbox[.own].map(\.title) == ["Mine"])
        // One of two has approved.
        #expect(inbox[.waiting][1].decision == nil)
        _ = try await client(fake).inbox()
        #expect(fake.calls("/2.0/user?").count == 1 && fake.calls("%22%7Blinh%7D%22").count == 3)
        // The token is nowhere among the arguments.
        #expect(!fake.calls.contains { $0.contains(token) } && fake.settings.contains("oauth2-bearer = \"\(token)\""))
    }

    @Test func theDetails() async throws {
        let fake = try fake()
        try fake.answerHTTP("/pullrequests/12?", FakeGitHub.json(FakeBitbucket.pull(12, "Coupons", reviewers: ["linh": "approved", "an": nil])))
        // The latest first, as it is asked for.
        try fake.answerHTTP("/pullrequests/12/comments?", FakeBitbucket.page([
            FakeBitbucket.comment(8, "Old", line: (nil, 3), ["inline": ["path": "src/cart.ts", "to": 3, "from": NSNull(), "outdated": true]]), FakeBitbucket.comment(7, "Draft", ["pending": true]),
            FakeBitbucket.comment(6, "", ["deleted": true]), FakeBitbucket.comment(5, "Removed?", line: (4, nil), ["resolution": ["type": "x"]]), FakeBitbucket.comment(4, "Yes @{557058:an}", author: "mai", parent: 3, line: (nil, 2)),
            FakeBitbucket.comment(3, "So?", parent: 2, line: (nil, 2)), FakeBitbucket.comment(2, "Why?", line: (nil, 2)), FakeBitbucket.comment(1, "Nice @{557058:nobody}")]))
        try fake.answerHTTP("/pullrequests/12/statuses", FakeGitHub.json(["values": [["name": "Pipeline", "key": "p", "state": "SUCCESSFUL", "url": "https://example.com/1"], ["key": "x", "state": "INPROGRESS"], ["key": "y", "state": "STOPPED"], ["key": "z", "state": "FAILED"]]]))
        let details = try await client(fake).details(of: id)
        #expect(details.body == "Asked by @mai" && details.headCommit == "aaaaaaaaaaaa" && details.isApprovedByViewer && !details.isOwn && details.fileCount == 0)
        #expect(details.checks.map(\.state) == [.passed, .running, .skipped, .failed] && details.checks[0].url != nil)
        #expect(details.reviewers.map(\.name) == ["an", "linh"] && details.reviewers.map(\.state) == [nil, .approved])
        #expect(details.events.map(\.body) == ["", "Nice @someone", "", "", "", "", ""] && details.events[0].review == .approved && details.events[4].comments.map(\.body) == ["Yes @an"])
        #expect(details.threads.map(\.id) == ["2", "5"] && details.threads[0].comments.map(\.id) == [2, 3, 4] && details.threads.map(\.isResolved) == [false, true] && details.threads.map(\.spot.isOld) == [false, true])
        let counted = details.counting([PullRequestFile(file: ChangedFile(path: "a", oldPath: nil, status: .added), additions: 3, deletions: 1)])
        #expect(counted.additions == 3 && counted.deletions == 1 && counted.fileCount == 1)
    }

    @Test func merging() async throws {
        let fake = try fake(), client = client(fake)
        let target: [String: Any] = ["branch": ["name": "main", "merge_strategies": ["merge_commit", "squash", "rebase_merge", "a_new_one"], "default_merge_strategy": "squash"], "commit": ["hash": "bbbbbbbbbbbb"]]
        try fake.answerHTTP("/pullrequests/12?", FakeGitHub.json(FakeBitbucket.pull(12, "Coupons", ["destination": target])))
        try fake.answerHTTP("/comments?", FakeBitbucket.page([]))
        try fake.answerHTTP("/statuses", FakeBitbucket.page([]))
        try fake.answerHTTP("/pullrequests/12/merge", "{}")
        let pull = try await client.details(of: id)
        #expect(pull.merging == MergeOptions([.squash, .merge, .rebaseMerge], usual: nil, blocker: nil))
        try await client.merge(pull, by: .rebaseMerge)
        #expect(fake.calls.last?.contains("/pullrequests/12/merge ") == true && fake.calls.last?.contains("\"merge_strategy\":\"rebase_merge\"") == true)
    }

    @Test func filesAndTheirDiffs() async throws {
        let fake = try fake()
        func side(_ path: String) -> [String: Any] { ["path": path] }
        try fake.answerHTTP("/pullrequests/12?", FakeGitHub.json(FakeBitbucket.pull(12, "Coupons")))
        try fake.answerHTTP("/pullrequests/12/comments?", FakeBitbucket.page([]))
        try fake.answerHTTP("/pullrequests/12/statuses", FakeBitbucket.page([]))
        try fake.answerHTTP("/merge-base/aaaaaaaaaaaa..bbbbbbbbbbbb", "{\"hash\":\"cccc\"}")
        try fake.answerHTTP("/pullrequests/12/diffstat?", FakeBitbucket.page([["old": side("src/cart.ts"), "new": side("src/my cart.ts"), "lines_added": 1, "lines_removed": 1]], next: "https://api.bitbucket.org/2.0/more?page=2"))
        try fake.answerHTTP("/2.0/more?page=2", FakeBitbucket.page([["old": NSNull(), "new": side("new.ts"), "lines_added": 2, "lines_removed": 0], ["old": side("gone.ts"), "new": NSNull()]], next: "https://example.com/elsewhere"))
        try fake.answerHTTP("/src/cccc/src/cart.ts", "one\ntwo\n")
        try fake.answerHTTP("/src/aaaaaaaaaaaa/src/my%20cart.ts", "one\n2\n")
        let client = client(fake), files = try await client.files(of: try await client.details(of: id))
        #expect(files.map(\.file.status) == [.renamed, .added, .deleted] && files.map(\.additions) == [1, 2, 0] && files[0].file.revision == FileRevision(commit: "aaaaaaaaaaaa", parent: "cccc", pullRequest: id))
        guard case .diff(let diff) = try await client.load(files[0].file) else { Issue.record("no diff"); return }
        #expect(diff.hunks == [Hunk(old: 1..<2, new: 1..<2)])
        // The token goes to no other server.
        #expect(fake.calls("example.com/elsewhere").isEmpty)
    }

    @Test func whatIsSent() async throws {
        let fake = try fake()
        try fake.answerHTTP("--data-binary", "{}", code: 201)
        try fake.answerHTTP("/resolve", "", code: 204)
        let client = client(fake), path = "https://api.bitbucket.org/2.0/repositories/shop/coffee/pullrequests/12"
        func sent(_ index: Int) throws -> NSDictionary? {
            let text = fake.calls[index].components(separatedBy: " <<< ")[1].trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary
        }
        try await client.send(.approve, "Thanks", to: id, commit: "aaaa")
        try await client.send(.requestChanges, "", to: id, commit: "aaaa")
        #expect(fake.calls.count == 3 && fake.calls[0].contains("\(path)/approve ") && fake.calls[1].contains("\(path)/comments ") && fake.calls[2].contains("\(path)/request-changes "))
        #expect(try sent(0) == nil && sent(1) == ["content": ["raw": "Thanks"]])

        try fake.answerHTTP("/pullrequests/12?", FakeGitHub.json(FakeBitbucket.pull(12, "Coupons")))
        try fake.answerHTTP("/comments?", FakeBitbucket.page([]))
        try fake.answerHTTP("/statuses", FakeBitbucket.page([]))
        let pull = try await client.details(of: id), before = fake.calls.count, line = CodeLine(kind: .added, old: 1, new: 1)
        try await client.comment("Why?", on: CommentPlace(spot: CodeSpot(path: "a.ts", lines: 4...4, isOld: true), oldPath: "a.ts", first: line, last: line), of: pull)
        try await client.comment("All", on: CommentPlace(spot: CodeSpot(path: "a.ts", lines: 2...5, isOld: false), oldPath: "a.ts", first: line, last: line), of: pull)
        let said = PullRequestThread.Comment(id: 77, author: "an", date: .now, body: "Why?")
        try await client.reply("Because", to: PullRequestThread(id: "77", spot: CodeSpot(path: "a.ts", lines: 2...2, isOld: false), isResolved: false, comments: [said]), of: id)
        for isResolved in [true, false] { try await client.resolve(PullRequestThread(id: "77", spot: CodeSpot(path: "a.ts", lines: 2...2, isOld: false), isResolved: !isResolved, comments: []), isResolved, of: id) }
        #expect(fake.calls("/comments/77/resolve").count == 2 && fake.calls("--request DELETE").count == 1)
        #expect(try sent(before) == ["content": ["raw": "Why?"], "inline": ["path": "a.ts", "from": 4]])
        #expect(try sent(before + 1) == ["content": ["raw": "All"], "inline": ["path": "a.ts", "to": 5, "start_to": 2]])
        #expect(try sent(before + 2) == ["content": ["raw": "Because"], "parent": ["id": 77]])
    }

    @Test func asksPeopleForAReview() async throws {
        let fake = try fake()
        try fake.answerHTTP("/pullrequests?state=OPEN", FakeBitbucket.page([FakeBitbucket.pull(1, "One", author: "an", reviewers: ["linh": nil]), FakeBitbucket.pull(2, "Two", author: "linh", reviewers: ["binh": nil])]))
        try fake.answerHTTP("--request PUT", "{}")
        let path = "/pullrequests/12?fields=title"
        try fake.answerHTTP(path, FakeGitHub.json(["title": "Coupons", "description": "Takes it *off*", "reviewers": [["uuid": "{old}"]]]))
        try fake.answerHTTP("/pullrequests/12?", FakeGitHub.json(FakeBitbucket.pull(12, "Coupons")))
        try fake.answerHTTP("/comments?", FakeBitbucket.page([]))
        try fake.answerHTTP("/statuses", FakeBitbucket.page([]))
        let client = client(fake), pull = try await client.details(of: id), people = try await client.candidates(for: pull)
        #expect(people.map(\.name) == ["an", "linh", "binh"])
        try await client.request([people[0]], for: pull)
        let call = try #require(fake.calls.last)
        #expect(call.contains("--request PUT") && call.contains("repositories/shop/coffee/pullrequests/12 "))
        let sent = try JSONSerialization.jsonObject(with: Data(call.components(separatedBy: " <<< ")[1].utf8)) as? NSDictionary
        // All that could be lost goes along.
        #expect(sent?["title"] as? String == "Coupons" && sent?["description"] as? String == "Takes it *off*" && (sent?["reviewers"] as? [[String: String]])?.first == ["uuid": "{old}"] && (sent?["reviewers"] as? [Any])?.count == 2)
    }

    @Test func problems() async throws {
        let fake = try FakeGitHub("curl")
        func problem(_ code: Int, _ output: String = "") async throws -> ReviewProblem? {
            try fake.answerHTTP("/2.0/user?", output, code: code)
            do { _ = try await client(fake).viewer(); return nil } catch { return error as? ReviewProblem }
        }
        #expect(try await problem(401) == .notLoggedIn(.bitbucket))
        #expect(try await problem(404, #"{"type":"error","error":{"message":"No such thing","detail":"a text"}}"#) == .failed("No such thing"))
        #expect(try await problem(403, #"{"error":{"message":"Scopes are missing.","detail":{"required":["read:user:bitbucket"],"granted":["read:repository:bitbucket"]}}}"#)
            == .failed("Scopes are missing. The token needs read:user:bitbucket."))
        #expect(try await problem(429)?.text.contains("per hour") == true)
        try fake.answer("/2.0/user?", "", errors: "curl: (6) Could not resolve host\n000", status: 6)
        await #expect(throws: ReviewProblem.offline(.bitbucket)) { try await client(fake).viewer() }
        // A quote would end the line in curl's settings.
        let odd = BitbucketClient(repositories: [], token: "abcdefgh\"\nurl = x", environment: fake.environment, executable: fake.executable)
        await #expect(throws: ReviewProblem.notLoggedIn(.bitbucket)) { try await odd.viewer() }
    }
}
