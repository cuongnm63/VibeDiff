import CryptoKit
import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite struct GitLabClientTests {
    private let id = PullRequestID(repository: "shop/web/coffee", number: 12, service: .gitLab), head = String(repeating: "a", count: 40), base = String(repeating: "c", count: 40)

    private func client(_ fake: FakeGitHub) throws -> GitLabClient { try #require(GitLabClient(host: "code.example.com", environment: fake.environment)) }
    private func sent(_ call: String) throws -> NSDictionary? { try JSONSerialization.jsonObject(with: Data(call.split(separator: " <<< ", maxSplits: 1)[1].utf8)) as? NSDictionary }

    @Test func onlyTheRepositoriesOfAProject() async throws {
        let fake = try FakeGitHub("glab")
        try fake.answer("reviewRequestedMergeRequests", FakeGitLab.inbox(asked: [FakeGitLab.row(1, "Coupons")]))
        let one = try #require(GitLabClient(host: "code.example.com", repositories: ["shop/web/coffee"], environment: fake.environment))
        #expect(try await one.inbox()[.waiting].count == 1 && fake.calls(#"projectPath: \"shop\/web\/coffee\", state: opened"#).count == 1)
        // With several, what others have is left out here.
        let two = try #require(GitLabClient(host: "code.example.com", repositories: ["mai/tea", "mai/milk"], environment: fake.environment))
        #expect(try await two.inbox()[.waiting].isEmpty && !fake.calls[1].contains("projectPath"))
    }

    @Test func theInbox() async throws {
        let fake = try FakeGitHub("glab")
        try fake.answer("reviewRequestedMergeRequests", FakeGitLab.inbox(
            asked: [FakeGitLab.row(1, "New"), FakeGitLab.row(2, "Seen", reviewing: "REQUESTED_CHANGES"), FakeGitLab.row(3, "Mine", author: "linh"), FakeGitLab.row(4, "Again", reviewing: "UNAPPROVED")],
            own: [FakeGitLab.row(3, "Mine", author: "linh", ["detailedMergeStatus": "MERGEABLE", "headPipeline": NSNull()])]))
        let inbox = try await client(fake).inbox()
        #expect(inbox.viewer == "linh" && inbox[.waiting].map(\.id.number) == [1, 4] && inbox[.reviewing].map(\.ownReview) == [.changesRequested])
        #expect(inbox[.own].map(\.canMerge) == [true] && inbox[.own][0].checks == nil)
        #expect(inbox[.waiting][0].id.label == "!1" && inbox[.waiting][0].checks == .passed && inbox[.waiting][0].decision == .reviewRequired)
        #expect(fake.calls[0].hasPrefix("api graphql --method POST --hostname code.example.com --input "))
    }

    @Test func theDetails() async throws {
        let fake = try FakeGitHub("glab")
        try fake.answer("discussions(last", FakeGitLab.details(FakeGitLab.row(12, "Coupons", reviewing: "UNREVIEWED"), [
            "approvedBy": ["nodes": [["username": "an"]]],
            "pipeline": ["jobs": ["nodes": [["name": "test", "status": "FAILED", "allowFailure": false, "webPath": "/shop/web/coffee/-/jobs/1"], ["name": "lint", "status": "FAILED", "allowFailure": true, "webPath": NSNull()],
                                             ["name": "build", "status": "RUNNING", "allowFailure": false, "webPath": NSNull()], ["name": "deploy", "status": "MANUAL", "allowFailure": true, "webPath": NSNull()]]]],
            "discussions": ["nodes": [
                FakeGitLab.talk("d1", [FakeGitLab.note(1, "Nice")]), FakeGitLab.talk("d2", [FakeGitLab.note(2, "approved this merge request", system: true)]), FakeGitLab.talk("d3", [FakeGitLab.note(3, "added 1 commit", system: true)]),
                FakeGitLab.talk("d4", resolved: true, [FakeGitLab.note(4, "Why?", line: (nil, 2)), FakeGitLab.note(5, "changed this line", system: true, line: (nil, 2)), FakeGitLab.note(6, "Because", author: "mai", line: (nil, 2))]),
                FakeGitLab.talk("d5", [FakeGitLab.note(7, "Old", line: (3, nil), head: "old")]), FakeGitLab.talk("d6", [FakeGitLab.note(8, "Gone", line: (3, nil))]), FakeGitLab.talk("d7", [FakeGitLab.note(9, "Same", line: (5, 4))]),
            ]],
        ]))
        let details = try await client(fake).details(of: id)
        #expect(details.headCommit == head && details.baseCommit == base && details.startCommit == String(repeating: "b", count: 40) && !details.isOwn && details.approvedCommit == nil)
        #expect(details.checks.map(\.state) == [.failed, .skipped, .running, .skipped] && details.checks[0].url?.absoluteString == "https://code.example.com/shop/web/coffee/-/jobs/1")
        #expect(details.reviewers == [.init(name: "linh", isTeam: false, state: nil), .init(name: "an", isTeam: false, state: .approved)])
        #expect(details.events.map(\.review) == [nil, .approved, nil, nil, nil, nil, nil] && details.events[0].body == "Nice" && details.events[1].body == "")
        #expect(details.events[2].comments == [.init(path: "src/cart.ts", line: 2, body: "Why?", id: 4)] && details.outdatedThreads.map(\.id) == ["d5"])
        // Not the one of an earlier push.
        #expect(details.threads.map(\.id) == ["d4", "d6", "d7"] && details.threads.map(\.spot.lines) == [2...2, 3...3, 4...4] && details.threads.map(\.spot.isOld) == [false, true, false])
        #expect(details.threads[0].isResolved && details.threads[0].comments.map(\.body) == ["Why?", "Because"])
    }

    @Test func merging() async throws {
        let fake = try FakeGitHub("glab"), client = try client(fake)
        func pull(_ status: String = "MERGEABLE", squashes: Bool, canMerge: Bool = true, isFixed: Bool = false) async throws -> PullRequestDetails {
            let row = FakeGitLab.row(12, "Coupons", ["detailedMergeStatus": status])
            try fake.answer("discussions(last", FakeGitLab.details(row, ["squashOnMerge": squashes, "userPermissions": ["canMerge": canMerge]], project: ["squashReadOnly": isFixed]))
            return try await client.details(of: id)
        }
        #expect(try await pull(squashes: true).merging == MergeOptions([.squash, .merge], usual: nil, blocker: nil))
        #expect(try await pull(squashes: false).merging?.methods == [.merge, .squash])
        #expect(try await pull(squashes: true, isFixed: true).merging?.methods == [.squash])
        #expect(try await pull(squashes: false, isFixed: true).merging?.methods == [.merge])
        #expect(try await pull("CI_STILL_RUNNING", squashes: true).merging?.blocker == "Its pipeline is still running")
        #expect(try await pull(squashes: true, canMerge: false).merging == nil)
        try fake.answer("/merge ", "{}")
        try await client.merge(pull(squashes: true), by: .squash)
        let call = try #require(fake.calls.last)
        #expect(call.contains("api projects/shop%2Fweb%2Fcoffee/merge_requests/12/merge --method PUT") && call.contains("\"squash\":true") && call.contains("\"sha\":\"\(head)\""))
    }

    @Test func filesAndTheirDiffs() async throws {
        let fake = try FakeGitHub("glab")
        try fake.answer("discussions(last", FakeGitLab.details(FakeGitLab.row(12, "Coupons")))
        try fake.answer("diffStats {", FakeGitHub.json(["data": ["project": ["mergeRequest": ["diffStats": [["path": "src/my cart.ts", "additions": 1, "deletions": 1], ["path": "new.ts", "additions": 2, "deletions": 0]]]]]]))
        try fake.answer("projects/shop%2Fweb%2Fcoffee/merge_requests/12/diffs", """
        {"new_path":"src/my cart.ts","old_path":"src/cart.ts","new_file":false,"renamed_file":true,"deleted_file":false,"diff":"@@"}
        {"new_path":"new.ts","old_path":"new.ts","new_file":true,"renamed_file":false,"deleted_file":false}
        """)
        try fake.answer("files/src%2Fcart.ts/raw?ref=\(base)", "one\ntwo\n")
        try fake.answer("files/src%2Fmy%20cart.ts/raw?ref=\(head)", "one\n2\n")
        let client = try client(fake), files = try await client.files(of: try await client.details(of: id))
        #expect(files.map(\.file.status) == [.renamed, .added] && files.map(\.additions) == [1, 2] && files[0].file.oldPath == "src/cart.ts" && files[0].file.revision?.label == "!12")
        guard case .diff(let diff) = try await client.load(files[0].file) else { Issue.record("no diff"); return }
        #expect(diff.hunks == [Hunk(old: 1..<2, new: 1..<2)])
    }

    @Test func whatIsSent() async throws {
        let fake = try FakeGitHub("glab")
        try fake.answer("discussions(last", FakeGitLab.details(FakeGitLab.row(12, "Coupons")))
        try fake.answer("mergeRequestRequestChanges", #"{"data":{"mergeRequestRequestChanges":{"errors":[]}}}"#)
        try fake.answer("--method POST", "{}")
        try fake.answer("--method PUT", "{}")
        let client = try client(fake), pull = try await client.details(of: id), path = "api projects/shop%2Fweb%2Fcoffee/merge_requests/12"
        func last() throws -> (String, NSDictionary?) { (String(fake.calls.last!.split(separator: " ").prefix(2).joined(separator: " ")), try sent(fake.calls.last!)) }

        try await client.send(.approve, "", to: id, commit: head)
        #expect(try last() == ("\(path)/approve", ["sha": head]))
        try await client.send(.requestChanges, "Say why", to: id, commit: head)
        #expect(fake.calls.count == 4 && fake.calls[2].contains("\"number\":\"12\""))
        #expect(try last() == ("\(path)/notes", ["body": "Say why"]))
        try await client.send(.comment, "Thanks", to: id, commit: head)
        #expect(try last() == ("\(path)/notes", ["body": "Thanks"]))

        let start = String(repeating: "b", count: 40)
        let place = CommentPlace(spot: CodeSpot(path: "src/b.ts", lines: 4...4, isOld: false), oldPath: "src/a.ts", first: .init(kind: .unchanged, old: 3, new: 4), last: .init(kind: .unchanged, old: 3, new: 4))
        try await client.comment("Why?", on: place, of: pull)
        let position: [String: Any] = ["position_type": "text", "base_sha": base, "start_sha": start, "head_sha": head, "old_path": "src/a.ts", "new_path": "src/b.ts", "old_line": 3, "new_line": 4]
        #expect(try last() == ("\(path)/discussions", ["body": "Why?", "position": position]))

        let lines = CommentPlace(spot: CodeSpot(path: "a.ts", lines: 2...4, isOld: false), oldPath: "a.ts", first: .init(kind: .unchanged, old: 2, new: 2), last: .init(kind: .added, old: 4, new: 4))
        try await client.comment("All", on: lines, of: pull)
        let name = Insecure.SHA1.hash(data: Data("a.ts".utf8)).map { String(format: "%02x", $0) }.joined()
        let range: NSDictionary = ["start": ["line_code": "\(name)_2_2", "old_line": 2, "new_line": 2], "end": ["line_code": "\(name)_4_4", "type": "new", "new_line": 4]]
        let placed = try last().1?["position"] as? NSDictionary
        #expect(placed?["line_range"] as? NSDictionary == range && placed?["new_line"] as? Int == 4 && placed?["old_line"] == nil)

        try await client.reply("Because", to: PullRequestThread(id: "d4", spot: place.spot, isResolved: false, comments: []), of: id)
        #expect(try last() == ("\(path)/discussions/d4/notes", ["body": "Because"]))
        try await client.resolve(PullRequestThread(id: "d4", spot: place.spot, isResolved: false, comments: []), true, of: id)
        #expect(try fake.calls("/discussions/d4 --method PUT").count == 1 && last() == ("\(path)/discussions/d4", ["resolved": true]))
        #expect(fake.calls.allSatisfy { !$0.split(separator: " <<< ")[0].contains("Because") && $0.contains("--hostname code.example.com") })
    }

    @Test func asksPeopleForAReview() async throws {
        let fake = try FakeGitHub("glab"), path = "api projects/shop%2Fweb%2Fcoffee/merge_requests/12"
        try fake.answer("discussions(last", FakeGitLab.details(FakeGitLab.row(12, "Coupons")))
        try fake.answer("/users?", #"{"id":3,"username":"an","name":"An Le"}"# + "\n" + #"{"id":4,"username":"linh","name":"linh"}"# + "\n")
        try fake.answer("--method PUT", #"{"reviewers":[{"id":3,"username":"an"},{"id":4,"username":"linh"},{"id":9,"username":"old"}]}"#)
        try fake.answer("\(path) ", #"{"reviewers":[{"id":9,"username":"old"}]}"#)
        let client = try client(fake), pull = try await client.details(of: id), people = try await client.candidates(for: pull)
        #expect(people.map(\.name) == ["an", "linh"] && people.map(\.detail) == ["An Le", ""])
        // Who was asked before stays.
        try await client.request(people, for: pull)
        #expect(fake.calls.last?.hasPrefix("\(path) --method PUT") == true)
        #expect(try sent(fake.calls.last!) == ["reviewer_ids": [3, 4, 9]])
        // The free edition says nothing about those it leaves out.
        try fake.answer("--method PUT", #"{"reviewers":[{"id":3,"username":"an"}]}"#)
        await #expect(throws: ReviewProblem.self) { try await client.request(people, for: pull) }
    }

    @Test func problems() async throws {
        #expect(GitLabClient(host: "gitlab.com", environment: ["PATH": "/var/empty"]) == nil)
        let fake = try FakeGitHub("glab")
        func problem(_ errors: String, _ output: String = "", _ status: Int = 1) async throws -> ReviewProblem? {
            try fake.answer("graphql", output, errors: errors, status: status)
            do { _ = try await client(fake).inbox(); return nil } catch { return error as? ReviewProblem }
        }
        #expect(try await problem("glab: 401 Unauthorized (HTTP 401)") == .notLoggedIn(.gitLab))
        #expect(try await problem("\n   ERROR  \n\n  Get \"https://code.example.com\": dial tcp: lookup code.example.com: no such host.\n") == .offline(.gitLab))
        #expect(try await problem("glab: 500 Broken (HTTP 500)") == .failed("500 Broken (HTTP 500)"))
        #expect(try await problem("", #"{"data":{"currentUser":null}}"#, 0) == .notLoggedIn(.gitLab))
        #expect(try await problem("", #"{"errors":[{"message":"Field 'x' doesn't exist"}]}"#, 0) == .failed("Field 'x' doesn't exist"))
        // A push in the meantime.
        try fake.answer("/approve", "{}", errors: "glab: 409 SHA does not match HEAD of source branch (HTTP 409)", status: 1)
        await #expect(throws: ReviewProblem.failed("New commits were pushed in the meantime. Nothing was sent.")) { try await client(fake).send(.approve, "", to: id, commit: head) }
        await #expect(throws: ReviewProblem.self) { try await client(fake).details(of: PullRequestID(repository: "shop/../x", number: 1, service: .gitLab)) }
    }
}

private func == (left: (String, NSDictionary?), right: (String, [String: Any])) -> Bool { left.0 == right.0 && left.1 == right.1 as NSDictionary }
