import Foundation
import Testing
import VibeDiffTestSupport

@Suite struct FixturePrivacyTests {
    private func files() throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let walker = try #require(FileManager.default.enumerator(at: Fixture.directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]))
        return walker.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) == true && !$0.path.contains("__pycache__") }
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test func fixturesHoldNoPersonalData() throws {
        let patterns = [
            #"/Users/(?!user\b)"#, #"/private/tmp/claude-\d"#, #"sk-ant-(?!api03-mock)"#,
            #"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#,
        ].map { try! Regex($0) }
        let allowedEmail = try Regex(#"noreply@anthropic\.com|[A-Za-z0-9._%+-]+@example\.com"#)
        let host = ProcessInfo.processInfo.hostName
        let literals = [NSUserName(), host, String(host.prefix { $0 != "." })]
            .filter { $0.count >= 4 && !["user", "root"].contains($0.lowercased()) }

        let all = try files()
        #expect(all.count > 30)
        for url in all {
            let content = try text(url)
            for pattern in patterns {
                for match in content.matches(of: pattern) {
                    let found = String(content[match.range])
                    if found.contains("@"), found.wholeMatch(of: allowedEmail) != nil { continue }
                    Issue.record("\(url.lastPathComponent) holds \(found)")
                }
            }
            for literal in literals where content.localizedCaseInsensitiveContains(literal) {
                Issue.record("\(url.lastPathComponent) holds the name of this machine or user")
            }
        }
    }

    @Test func transcriptsKeepNoRenderedPrompts() throws {
        let transcripts = try files().filter { $0.lastPathComponent.hasPrefix("transcript_") && $0.pathExtension == "jsonl" }
        #expect(transcripts.count == 2)
        for url in transcripts {
            let content = try text(url)
            #expect(!content.contains(#""rendered":"#) && !content.contains(#""rendered": "#), "\(url.lastPathComponent)")
            #expect(!content.contains("OS Version:"), "\(url.lastPathComponent)")
        }
    }

    @Test func lineCountsAreUnchanged() throws {
        let expected = ["01_plain_text": 12, "04_tool_permission_allowed": 33, "12_permission_pending_interrupt_and_eof": 41,
                        "15_slash_commands": 63, "transcript_tool_allowed": 30]
        for (name, count) in expected {
            let lines = try text(Fixture.directory.appendingPathComponent(name + ".jsonl")).split(separator: "\n").count
            #expect(lines == count, "\(name)")
        }
    }
}
