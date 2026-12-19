import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct PlanUsageTests {
    private func usage(_ text: String) throws -> PlanUsage? { PlanUsage(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) }

    @Test func readsTheReport() throws {
        let usage = try #require(try usage(#"{"type":"assistant","usage_report":{"rate_limits":{"limits":[{"kind":"weekly_all","group":"weekly","percent":130,"resets_at":null},{"kind":"session","group":"session","percent":12.5,"resets_at":"2026-12-19T10:00:00.5Z","severity":"critical"},{"kind":"broken"},{"kind":"new_kind","percent":1,"scope":{"model":null,"surface":{"display_name":"Web"}}}]}}}"#))
        #expect(usage.limits.map(\.kind) == ["weekly_all", "session", "new_kind"] && usage.sevenDays?.percent == 100 && usage.limits[2].scope == "Web")
        let session = try #require(usage.fiveHours), reset = try Date("2026-12-19T10:00:00Z", strategy: .iso8601)
        #expect(session.resetsAt == reset && session.severity == "critical")
        #expect(session.percent(at: reset - 1) == 12.5 && session.percent(at: reset + 1) == 0)
    }

    @Test func aLoginWithoutAPlanHasNoLimits() throws {
        #expect(try usage(#"{"type":"assistant","message":{}}"#) == PlanUsage(limits: []))
        #expect(try usage(#"{"type":"assistant","usage_report":{"rate_limits":null}}"#) == PlanUsage(limits: []))
        #expect(try usage(#"{"type":"system","subtype":"init"}"#) == nil)
    }

    @Test func asksOutsideTheProjectAndLeavesNoConversation() async throws {
        let folder = try TemporaryFolder()
        defer { withExtendedLifetime(folder) {} }
        let file = folder.url.appendingPathComponent("claude")
        try "#!/bin/sh\npwd > \"\(folder.url.path)/where\"\nprintf '%s\\n' \"$@\" > \"\(folder.url.path)/arguments\"\necho '{\"type\":\"assistant\"}'\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let launch = ClaudeLaunch(executable: file, folder: folder.url, environment: ["PATH": "/usr/bin:/bin"], session: .continueLast)
        #expect(await launch.usage() == PlanUsage(limits: []))
        let arguments = try String(contentsOf: folder.url.appendingPathComponent("arguments"), encoding: .utf8)
        #expect(arguments.hasPrefix("-p\n/usage\n") && arguments.contains("--no-session-persistence"))
        #expect(try !String(contentsOf: folder.url.appendingPathComponent("where"), encoding: .utf8).contains(folder.url.lastPathComponent))
    }
}
