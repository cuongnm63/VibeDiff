import Foundation

/// A `gh`, or a `glab` or `curl`, that answers what a test says and writes down what it was asked. Nothing leaves the machine.
public final class FakeGitHub {
    public let folder: TemporaryFolder
    private var patterns: [String] = []

    public let executable: URL

    /// `curl` gets its settings on the standard input and writes the HTTP status behind the errors.
    public init(_ program: String = "gh") throws {
        folder = try TemporaryFolder()
        let script = folder.url.appendingPathComponent(program)
        executable = script
        try #"""
        #!/bin/sh
        here=$(dirname "$0")
        input=/dev/null
        before=
        for word in "$@"; do
          [ "$before" = --input ] && input="$word"
          [ "$before" = --data-binary ] && input="${word#@}"
          before="$word"
        done
        [ "${0##*/}" = curl ] && cat >> "$here/settings"
        text="$* <<< $(tr '\n' ' ' < "$input")"
        printf '%s\n' "$text" >> "$here/calls"
        for rule in "$here"/rules/*; do
          pattern=$(cat "$rule/pattern")
          case "$text" in *"$pattern"*)
            cat "$rule/errors" >&2
            cat "$rule/output"
            exit $(cat "$rule/status");;
          esac
        done
        [ "${0##*/}" = curl ] && { printf '\n404' >&2; exit 0; }
        echo "${0##*/}: Not Found (HTTP 404)" >&2
        exit 1
        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    public var environment: [String: String] { ["PATH": folder.url.path + ":/usr/bin:/bin", "HOME": folder.url.path] }

    /// For every call whose arguments or input contain `pattern`; the first pattern that fits is taken.
    public func answer(_ pattern: String, _ output: String, errors: String = "", status: Int = 0) throws {
        if !patterns.contains(pattern) { patterns.append(pattern) }
        let rule = folder.url.appendingPathComponent(String(format: "rules/%03d", patterns.firstIndex(of: pattern)!))
        try FileManager.default.createDirectory(at: rule, withIntermediateDirectories: true)
        // The pattern last: without it the rule fits nothing yet.
        for (name, text) in [("output", output), ("errors", errors), ("status", String(status)), ("pattern", pattern)] {
            try text.write(to: rule.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    public var calls: [String] {
        ((try? String(contentsOf: folder.url.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// What `curl` read from its standard input.
    public var settings: String { (try? String(contentsOf: folder.url.appendingPathComponent("settings"), encoding: .utf8)) ?? "" }

    public func calls(_ pattern: String) -> [String] { calls.filter { $0.contains(pattern) } }

    // MARK: Answers

    /// The fields that lists and details share; `more` replaces them.
    public static func pull(_ number: Int, _ title: String, repository: String = "shop/coffee", author: String = "mai", _ more: [String: Any] = [:]) -> [String: Any] {
        ["number": number, "title": title, "state": "OPEN", "isDraft": false, "reviewDecision": NSNull(), "mergeStateStatus": "BLOCKED", "updatedAt": "2026-12-20T08:00:00Z",
         "repository": ["nameWithOwner": repository], "author": ["login": author], "mergedBy": NSNull(), "viewerLatestReview": NSNull(),
         "statusCheckRollup": ["state": "SUCCESS"]].merging(more) { $1 }
    }

    public static func details(_ pull: [String: Any], _ more: [String: Any] = [:]) -> [String: Any] {
        pull.merging([
            "body": "Takes the **discount** off.", "url": "https://github.com/shop/coffee/pull/\(pull["number"]!)", "additions": 3, "deletions": 1, "changedFiles": 2,
            "headRefName": "coupon", "baseRefName": "main", "headRefOid": String(repeating: "a", count: 40), "baseRefOid": String(repeating: "b", count: 40),
            "viewerDidAuthor": false, "rollup": ["contexts": ["nodes": [["name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"]]]],
            "reviewRequests": ["nodes": [["requestedReviewer": ["login": "linh"]]]], "latestReviews": ["nodes": []], "comments": ["nodes": []], "reviews": ["nodes": []],
        ]) { $1 }.merging(more) { $1 }
    }

    public static func merging(_ methods: [String] = ["merge", "squash", "rebase"], usual: String = "SQUASH", permission: String = "WRITE") -> [String: Any] {
        ["mergeCommitAllowed": methods.contains("merge"), "squashMergeAllowed": methods.contains("squash"), "rebaseMergeAllowed": methods.contains("rebase"),
         "viewerDefaultMergeMethod": usual, "viewerPermission": permission]
    }

    /// The teams of the organization, by slug, name and their repositories.
    public func answerTeams(_ teams: [(slug: String, name: String, repositories: [String])]) throws {
        try answer("teams(first", Self.json(["data": ["organization": ["teams": [
            "pageInfo": ["hasNextPage": false, "endCursor": NSNull()],
            "nodes": teams.map { ["slug": $0.slug, "name": $0.name, "repositories": ["nodes": $0.repositories.map { ["nameWithOwner": $0] }]] as [String: Any] },
        ] as [String: Any]]]]))
    }

    public static func json(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value, options: .sortedKeys), as: UTF8.self) }

    public func answerInbox(waiting: [[String: Any]] = [], reviewing: [[String: Any]] = [], own: [[String: Any]] = []) throws {
        try answer("review-requested:@me", Self.json(["data": ["viewer": ["login": "linh"], "waiting": ["nodes": waiting], "reviewing": ["nodes": reviewing],
                                                                 "own": ["nodes": own]]]))
    }

    /// `repository`: what it allows, such as `merging`.
    public func answerDetails(_ details: [String: Any], repository: [String: Any] = [:]) throws {
        try answer("\"number\":\(details["number"]!)", Self.json(["data": ["repository": repository.merging(["pullRequest": details]) { $1 }]]))
    }
}
