import Foundation

/// What Linear answers, for a `FakeGitHub("curl")`.
public enum FakeLinear {
    public static func state(_ name: String, _ type: String = "started", position: Double = 1, color: String = "#f2c94c") -> [String: Any] {
        ["id": "state-\(name)", "name": name, "type": type, "position": position, "color": color]
    }

    public static func issue(_ number: Int, _ title: String, state: [String: Any] = state("In Progress"), _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": "issue-\(number)", "identifier": "TEA-\(number)", "title": title, "url": "https://linear.app/tea/issue/TEA-\(number)", "branchName": "mai/tea-\(number)-\(title.lowercased().replacingOccurrences(of: " ", with: "-"))",
         "priority": 0, "updatedAt": "2026-12-20T08:00:00.000Z", "state": state, "project": NSNull(), "parent": NSNull(), "labels": ["nodes": []]].merging(more) { $1 }
    }

    public static func inbox(_ issues: [[String: Any]], teams: [String] = ["TEA"]) -> String {
        FakeGitHub.json(["data": ["organization": ["name": "Tea Shop"], "teams": ["nodes": teams.map { ["key": $0] }], "viewer": ["displayName": "linh", "assignedIssues": ["nodes": issues]] as [String: Any]] as [String: Any]])
    }

    /// As the parent of an issue that `issue` made.
    public static func parent(_ number: Int, _ title: String) -> [String: Any] { ["parent": ["id": "issue-\(number)", "identifier": "TEA-\(number)", "title": title]] }

    public static func projects(_ names: [String]) -> String {
        FakeGitHub.json(["data": ["projects": ["nodes": names.map { ["id": "project-\($0)", "name": $0] }]]])
    }

    public static func comment(_ id: String, _ body: String, author: String? = "an", parent: String? = nil, minute: Int = 0, resolved: Bool = false) -> [String: Any] {
        ["id": id, "body": body, "createdAt": String(format: "2026-12-20T09:%02d:00.123Z", minute), "resolvedAt": resolved ? "2026-12-20T10:00:00.000Z" : NSNull(), "parent": parent.map { ["id": $0] as Any } ?? NSNull(),
         "user": author.map { ["displayName": $0] as Any } ?? NSNull(), "externalUser": NSNull(), "botActor": author == nil ? ["name": "GitHub"] as Any : NSNull()]
    }

    public static func details(_ issue: [String: Any], states: [[String: Any]] = [state("Todo", "unstarted"), state("In Progress"), state("Done", "completed")], comments: [[String: Any]] = [], _ more: [String: Any] = [:]) -> String {
        let whole = issue.merging(["description": "Counts the **cups**.", "createdAt": "2026-12-19T08:00:00.000Z", "dueDate": NSNull(), "estimate": NSNull(), "assignee": ["displayName": "linh"], "creator": ["displayName": "mai"],
                                   "team": ["name": "Tea", "states": ["nodes": states]] as [String: Any], "attachments": ["nodes": []], "comments": ["nodes": comments], "children": ["nodes": []]]) { $1 }.merging(more) { $1 }
        return FakeGitHub.json(["data": ["issue": whole]])
    }
}
