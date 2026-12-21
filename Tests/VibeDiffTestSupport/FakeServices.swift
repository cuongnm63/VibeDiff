import Foundation

/// What GitLab answers, for a `FakeGitHub("glab")`.
public enum FakeGitLab {
    public static func row(_ number: Int, _ title: String, author: String = "mai", reviewing state: String? = "UNREVIEWED", _ more: [String: Any] = [:]) -> [String: Any] {
        ["iid": String(number), "title": title, "state": "opened", "draft": false, "detailedMergeStatus": "NOT_APPROVED", "updatedAt": "2026-12-20T08:00:00Z", "project": ["fullPath": "shop/web/coffee"],
         "author": ["username": author], "mergeUser": NSNull(), "reviewers": ["nodes": state.map { [["username": "linh", "mergeRequestInteraction": ["reviewState": $0]]] } ?? []],
         "headPipeline": ["status": "SUCCESS"]].merging(more) { $1 }
    }

    public static func inbox(asked: [[String: Any]], own: [[String: Any]] = [], completed: [[String: Any]] = []) -> String {
        FakeGitHub.json(["data": ["currentUser": ["username": "linh", "asked": ["nodes": asked], "own": ["nodes": own], "completed": ["nodes": completed]]]])
    }

    public static func refs(_ head: String) -> [String: Any] { ["baseSha": String(repeating: "c", count: 40), "headSha": head, "startSha": String(repeating: "b", count: 40)] }

    public static func note(_ id: Int, _ body: String, author: String = "an", system: Bool = false, line: (old: Int?, new: Int?)? = nil, head: String = String(repeating: "a", count: 40)) -> [String: Any] {
        ["id": "gid://gitlab/Note/\(id)", "system": system, "author": ["username": author], "createdAt": "2026-12-20T09:00:0\(id % 10)Z", "body": body,
         "position": line.map { ["oldLine": $0.old as Any? ?? NSNull(), "newLine": $0.new as Any? ?? NSNull(), "newPath": "src/cart.ts", "oldPath": "src/cart.ts", "diffRefs": refs(head)] as Any } ?? NSNull()]
    }

    public static func talk(_ id: String, resolved: Bool = false, _ notes: [[String: Any]]) -> [String: Any] { ["id": "gid://gitlab/Discussion/\(id)", "resolved": resolved, "notes": ["nodes": notes]] }

    public static func details(_ row: [String: Any], _ more: [String: Any] = [:], project: [String: Any] = [:]) -> String {
        let pull = row.merging(["description": "Takes the **discount** off.", "webUrl": "https://code.example.com/shop/web/coffee/-/merge_requests/\(row["iid"]!)",
                                "diffStatsSummary": ["additions": 2, "deletions": 1, "fileCount": 2], "sourceBranch": "coupon", "targetBranch": "main", "diffRefs": refs(String(repeating: "a", count: 40)),
                                "approvedBy": ["nodes": []], "pipeline": ["jobs": ["nodes": [["name": "test", "status": "SUCCESS", "allowFailure": false, "webPath": "/shop/web/coffee/-/jobs/1"]]]],
                                "discussions": ["nodes": []]]) { $1 }.merging(more) { $1 }
        return FakeGitHub.json(["data": ["currentUser": ["username": "linh"], "project": project.merging(["mergeRequest": pull]) { $1 }]])
    }
}

/// What Bitbucket answers, for a `FakeGitHub("curl")`.
public enum FakeBitbucket {
    public static func person(_ name: String) -> [String: Any] { ["uuid": "{\(name)}", "nickname": name, "display_name": name.capitalized, "account_id": "557058:\(name)"] }

    public static func pull(_ number: Int, _ title: String, author: String = "mai", reviewers: [String: String?] = ["linh": nil], _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": number, "title": title, "state": "OPEN", "draft": false, "updated_on": "2026-12-20T08:00:00.123456+00:00", "author": person(author), "closed_by": NSNull(),
         "reviewers": reviewers.keys.sorted().map(person),
         "participants": reviewers.sorted { $0.key < $1.key }.map { ["user": person($0.key), "role": "REVIEWER", "state": $0.value ?? NSNull(), "participated_on": $0.value == nil ? NSNull() : "2026-12-20T08:30:00.5+00:00"] as [String: Any] },
         "source": ["branch": ["name": "coupon"], "commit": ["hash": "aaaaaaaaaaaa"]], "destination": ["branch": ["name": "main"], "commit": ["hash": "bbbbbbbbbbbb"]],
         "summary": ["raw": "Asked by @{557058:mai}"], "links": ["html": ["href": "https://bitbucket.org/shop/coffee/pull-requests/\(number)"]]].merging(more) { $1 }
    }

    public static func comment(_ id: Int, _ text: String, author: String = "an", parent: Int? = nil, line: (old: Int?, new: Int?)? = nil, _ more: [String: Any] = [:]) -> [String: Any] {
        var comment: [String: Any] = ["id": id, "created_on": "2026-12-20T09:00:0\(id % 10).000001+00:00", "content": ["raw": text], "user": person(author), "deleted": false, "pending": false]
        if let parent { comment["parent"] = ["id": parent] }
        if let line { comment["inline"] = ["path": "src/cart.ts", "from": line.old as Any? ?? NSNull(), "to": line.new as Any? ?? NSNull()] }
        return comment.merging(more) { $1 }
    }

    public static func page(_ values: [[String: Any]], next: String? = nil) -> String { FakeGitHub.json(next.map { ["values": values, "next": $0] } ?? ["values": values]) }
}

extension FakeGitHub {
    /// For `curl`, with the HTTP status that it writes behind the errors.
    public func answerHTTP(_ pattern: String, _ output: String, code: Int = 200) throws { try answer(pattern, output, errors: "\n\(code)") }
}
