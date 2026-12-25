import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite struct LinearClientTests {
    private let key = "lin_api_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")

    private func client(_ fake: FakeGitHub) -> LinearClient { LinearClient(key: key, environment: fake.environment, executable: fake.executable) }

    @Test func theInbox() async throws {
        let fake = try FakeGitHub("curl"), todo = FakeLinear.state("Todo", "unstarted"), review = FakeLinear.state("In Review", position: 2)
        try fake.answerHTTP("assignedIssues", FakeLinear.inbox([
            FakeLinear.issue(1, "Later", state: todo), FakeLinear.issue(2, "Low", ["priority": 4]), FakeLinear.issue(3, "Urgent", ["priority": 1, "project": ["name": "Menu"], "labels": ["nodes": [["name": "Bug", "color": "#eb5757"]]]]),
            FakeLinear.issue(4, "None"), FakeLinear.issue(5, "Look", state: review), FakeLinear.issue(6, "Someday", state: FakeLinear.state("Backlog", "a new one"))]))
        let inbox = try await client(fake).inbox()
        #expect(inbox.viewer == "linh" && inbox.workspace == "Tea Shop" && inbox.teams == ["TEA"])
        #expect(inbox.groups.map(\.state.name) == ["In Review", "In Progress", "Todo", "Backlog"] && inbox.groups[1].issues.map(\.number) == ["TEA-3", "TEA-2", "TEA-4"])
        #expect(inbox.issues[2].labels == [LinearLabel(name: "Bug", color: "#eb5757")] && inbox.issues[2].project == "Menu" && inbox.issues[2].priorityName == "Urgent")
        // The key is nowhere among the arguments.
        #expect(!fake.calls.contains { $0.contains(key) || $0.contains("--location") } && fake.settings.contains("header = \"Authorization: \(key)\""))
    }

    @Test func anIssue() async throws {
        let fake = try FakeGitHub("curl")
        try fake.answerHTTP("\"id\":\"TEA-7\"", FakeLinear.details(FakeLinear.issue(7, "Count cups"), comments: [
            FakeLinear.comment("c", "Yes", parent: "a", minute: 3), FakeLinear.comment("b", "Linked", author: nil, minute: 2), FakeLinear.comment("a", "Also mugs?", minute: 1, resolved: true)],
            ["attachments": ["nodes": [["title": "PR", "url": "https://example.com/1"]]], "dueDate": "2026-12-31", "estimate": 2]))
        let details = try await client(fake).details(of: "TEA-7")
        #expect(details.issue.branch == "mai/tea-7-count-cups" && details.body == "Counts the **cups**." && details.due == "2026-12-31" && details.estimate == 2 && details.creator == "mai")
        #expect(details.states.map(\.name) == ["In Progress", "Todo", "Done"] && details.links.map(\.title) == ["PR"])
        #expect(details.threads.map { $0.map(\.id) } == [["a", "c"], ["b"]] && details.comments[1].author == "GitHub" && details.comments[0].isResolved)
    }

    @Test func whatIsSent() async throws {
        let fake = try FakeGitHub("curl")
        try fake.answerHTTP("issueUpdate", "{\"data\":{\"done\":{\"success\":true}}}")
        try fake.answerHTTP("commentCreate", "{\"data\":{\"done\":{\"success\":true}}}")
        let state = LinearState(id: "s", name: "Done", color: "#000000", kind: .completed, position: 1)
        let issue = LinearIssue(id: "i", number: "TEA-7", title: "", url: URL(string: "https://linear.app")!, branch: "", state: state, updated: .now), client = client(fake)
        try await client.setState(state, of: issue)
        try await client.comment("Nice \"one\"", on: issue)
        #expect(fake.calls[0].contains("\"variables\":{\"id\":\"i\",\"state\":\"s\"}"))
        #expect(fake.calls[1].contains("{\"input\":{\"body\":\"Nice \\\"one\\\"\",\"issueId\":\"i\"}}"))
        try fake.answerHTTP("commentCreate", "{\"data\":{\"done\":{\"success\":false}}}")
        await #expect(throws: LinearProblem.failed("Linear did not take it.")) { try await client.comment("No", on: issue) }
    }

    @Test func whatGoesWrong() async throws {
        func problem(_ code: Int, _ text: String) -> LinearProblem? { LinearClient.problem(code, Data(text.utf8)) }
        #expect(problem(200, "{\"data\":{}}") == nil && problem(401, "") == .notLoggedIn && problem(502, "<html>") == .failed("Linear answered with HTTP 502."))
        #expect(problem(400, "{\"errors\":[{\"message\":\"x\",\"extensions\":{\"code\":\"AUTHENTICATION_ERROR\"}}]}") == .notLoggedIn)
        #expect(problem(200, "{\"errors\":[{\"message\":\"Entity not found\"}]}") == .failed("Entity not found"))
        #expect(problem(400, "{\"errors\":[{\"message\":\"x\",\"extensions\":{\"code\":\"RATELIMITED\"}}]}")?.text.contains("per hour") == true)
        let fake = try FakeGitHub("curl")
        await #expect(throws: LinearProblem.notLoggedIn) { try await LinearClient(key: "a\"\nurl = x", environment: fake.environment, executable: fake.executable).viewer() }
        #expect(fake.calls.isEmpty)
    }

    @Test func theNumberInABranch() {
        func number(_ branch: String) -> String? { LinearIssue.number(in: branch, teams: ["TEA", "OPS2"]) }
        #expect(number("mai/tea-12-count-cups") == "TEA-12" && number("fix-TEA-3") == "TEA-3" && number("utf-8-ops2-40/x") == "OPS2-40")
        #expect(number("main") == nil && number("fix/utf-8") == nil && number("tea-12b") == nil && number("steak-tea") == nil)
    }

    @Test func whatClaudeGets() {
        let state = LinearState(id: "s", name: "Todo", color: "", kind: .unstarted, position: 1)
        func text(_ title: String, _ body: String) -> String {
            ClaudeMention.issue(LinearDetails(issue: LinearIssue(id: "i", number: "TEA-7", title: title, url: URL(string: "https://linear.app/tea/issue/TEA-7")!, branch: "", state: state, updated: .now), body: body, created: .now))
        }
        #expect(text("Count\u{1B}\ncups", "") == "Linear issue TEA-7 \u{201C}Count  cups\u{201D}, https://linear.app/tea/issue/TEA-7 ")
        #expect(text("Cups", "Run\n```\nmake\n```\n\u{03}").hasSuffix("TEA-7:\n````\nRun\n```\nmake\n```\n````\n"))
    }
}
