import Foundation
import Testing
@testable import VibeDiffCore

struct ToolSummaryTests {
    private static let root = URL(fileURLWithPath: "/Users/user/projects/app", isDirectory: true)

    private static func title(_ name: String, _ input: [String: JSONValue]) -> String {
        ToolSummary.make(name: name, input: .object(input), root: root).title
    }

    private static func call(_ name: String, _ input: [String: JSONValue]) -> ToolCall {
        ToolCall(id: UUID().uuidString, name: name, input: .object(input), status: .running, result: nil, details: nil, children: [])
    }

    @Test func titles() {
        #expect(Self.title("Bash", ["command": "npm test\nnpm run lint"]) == "Bash: npm test")
        let long = String(repeating: "abcdefghij", count: 12)
        #expect(Self.title("Bash", ["command": .string(long)]) == "Bash: " + long.prefix(80) + "…")
        #expect(Self.title("Read", ["file_path": "src/a.ts"]) == "Read src/a.ts")
        #expect(Self.title("Read", ["file_path": "/Users/user/projects/app/src/a.ts"]) == "Read src/a.ts")
        #expect(Self.title("Grep", ["pattern": "foo"]) == "Search \"foo\"")
        #expect(Self.title("Glob", ["pattern": "*.ts"]) == "Find \"*.ts\"")
        #expect(Self.title("WebFetch", ["url": "https://example.com/x"]) == "Fetch example.com")
        #expect(Self.title("WebSearch", ["query": "swift testing"]) == "Search the web: swift testing")
        #expect(Self.title("Task", ["description": "Check"]) == "Agent: Check")
        #expect(Self.title("Agent", ["description": "Check"]) == "Agent: Check")
        #expect(Self.title("mcp__x__y", ["q": "hi"]) == "mcp__x__y: hi")
        #expect(Self.title("TodoWrite", ["todos": .array([])]) == "TodoWrite")
    }

    @Test func questionAndPlanTitlesSurviveAClosedCard() {
        func question(_ text: String) -> JSONValue {
            .object(["question": .string(text), "header": "H", "multiSelect": .bool(false), "options": .array([.object(["label": "A"])])])
        }
        let one = JSONValue.object(["questions": .array([question("Which color?")])])
        let two = JSONValue.object(["questions": .array([question("Which color?"), question("Which size?")])])
        let plan = JSONValue.object(["plan": "# Plan\n1. Create a.txt\n", "planFilePath": "/tmp/plan.md"])
        for (input, title) in [(one, "Question: Which color?"), (two, "2 questions: Which color? …")] {
            #expect(ToolSummary.make(name: "AskUserQuestion", input: input, root: Self.root).title == title)
            let kept = ToolSummary.essentials(name: "AskUserQuestion", input: input)
            #expect(ToolSummary.make(name: "AskUserQuestion", input: kept, root: Self.root).title == title)
        }
        #expect(ToolSummary.make(name: "ExitPlanMode", input: plan, root: Self.root).title == "Plan")
        #expect(ToolSummary.essentials(name: "ExitPlanMode", input: plan) == .object([:]))
    }

    @Test func groups() {
        let reads = ["a.ts", "b.ts", "c.ts"].map { Self.call("Read", ["file_path": .string($0)]) }
        #expect(ToolSummary.group(reads, root: Self.root) == "Reading 3 files")
        let searches = ["foo", "bar"].map { Self.call("Grep", ["pattern": .string($0)]) }
        #expect(ToolSummary.group(searches, root: Self.root) == "Searching 2 times")
        let finds = ["*.ts", "*.css"].map { Self.call("Glob", ["pattern": .string($0)]) }
        #expect(ToolSummary.group(finds, root: Self.root) == "Searching 2 times")
        #expect(ToolSummary.group([reads[0]], root: Self.root) == "Read a.ts")
        func bash(_ command: String, _ description: String? = nil) -> ToolCall { Self.call("Bash", ["command": .string(command)].merging(description.map { ["description": .string($0)] } ?? [:]) { $1 }) }
        func edit(_ name: String, _ path: String) -> ToolCall { Self.call(name, ["file_path": .string(path)]) }
        var mixed = [bash("ls"), edit("Edit", "a.ts"), bash("pwd"), edit("Edit", "a.ts"), edit("Write", "b.ts"), reads[0]]
        for index in mixed.indices { mixed[index].status = .succeeded }
        #expect(ToolSummary.group(mixed, root: Self.root) == "Ran 2 commands, edited 2 files, read 1 file")
        mixed[2].status = .running
        #expect(ToolSummary.group(mixed, root: Self.root) == "Running 2 commands, editing 2 files, reading 1 file")
        // What Claude says about a command, else the command without its folder.
        #expect(ToolSummary.line(bash("cd /tmp/shop && npm test", "Run the tests"), root: Self.root).title == "Run the tests")
        #expect(ToolSummary.line(bash("cd \"/tmp/my shop\" && npm test"), root: Self.root).title == "Bash: npm test" && ToolSummary.line(bash("cd /tmp"), root: Self.root).title == "Bash: cd /tmp")
        #expect(ToolSummary.line(edit("Edit", "x"), root: Self.root).title.hasPrefix("Edit "))
        #expect(["mcp__claude_ai_Linear__save_issue", "mcp__claude-in-chrome__tabs_close_mcp", "mcp__odd"].map { ToolSummary.line(Self.call($0, [:]), root: Self.root).title } == ["Linear: save issue", "Claude in chrome: tabs close mcp", "mcp__odd"])
    }

    @Test func linksOnlyFilesInsideTheRepository() throws {
        let repo = try TemporaryRepo()
        try repo.write("src/a.ts")
        let real = repo.root.path
        #expect(real.hasPrefix("/private/var/"))
        let root = URL(fileURLWithPath: String(real.dropFirst("/private".count)), isDirectory: true)
        func summary(_ name: String, _ input: [String: JSONValue]) -> ToolSummary {
            ToolSummary.make(name: name, input: .object(input), root: root)
        }

        let edit = summary("Edit", ["file_path": .string(root.path + "/src/a.ts")])
        #expect(edit.filePath == "src/a.ts")
        #expect(edit.title == "Edit src/a.ts")
        #expect(summary("Edit", ["file_path": .string(real + "/src/a.ts")]).filePath == "src/a.ts")
        #expect(summary("Write", ["file_path": "a.txt"]).filePath == "a.txt")
        #expect(summary("MultiEdit", ["file_path": "src/../src/a.ts"]).filePath == "src/a.ts")
        #expect(summary("NotebookEdit", ["notebook_path": "n.ipynb"]).filePath == "n.ipynb")

        let outside = summary("Edit", ["file_path": "/etc/hosts"])
        #expect(outside.filePath == nil)
        #expect(outside.title == "Edit /etc/hosts")
        #expect(summary("Write", ["file_path": "../escape.txt"]).filePath == nil)

        #expect(summary("Edit", ["file_path": .string(root.path + "/gone.ts")]).filePath == "gone.ts")
        #expect(summary("Read", ["file_path": .string(root.path + "/src/a.ts")]).filePath == nil)
        #expect(summary("Bash", ["command": "cat src/a.ts"]).filePath == nil)
    }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}
