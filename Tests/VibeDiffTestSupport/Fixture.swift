import Foundation
import VibeDiffCore

/// One recorded Claude Code session from `Tests/Fixtures/ClaudeCode`; line numbers start at 1, as in `docs/claude-code-protocol.md`.
public struct Fixture {
    public struct Line {
        public let number: Int
        public let direction: String
        public let json: JSONValue?
        public let data: Data?
    }

    public static let directory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/ClaudeCode", isDirectory: true)

    public static var names: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(".jsonl".count)) }.sorted()
    }

    public let lines: [Line]

    public init(_ name: String) throws {
        let text = try String(contentsOf: Self.directory.appendingPathComponent(name + ".jsonl"), encoding: .utf8)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var lines: [Line] = []
        for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            let record = try decoder.decode(JSONValue.self, from: Data(raw.utf8))
            let direction = record["dir"]?.stringValue ?? ""
            let json = record["json"]
            let data = try json.map { try encoder.encode($0) } ?? record["text"]?.stringValue.map { Data($0.utf8) }
            lines.append(Line(number: offset + 1, direction: direction, json: json, data: data))
        }
        self.lines = lines
    }

    public func json(_ number: Int) -> JSONValue {
        lines[number - 1].json ?? .null
    }

    public func message(_ number: Int) -> IncomingMessage {
        IncomingMessage(line: lines[number - 1].data ?? Data())
    }

    public var outputs: [(number: Int, message: IncomingMessage)] {
        lines.filter { $0.direction == "out" }.map { ($0.number, message($0.number)) }
    }
}
