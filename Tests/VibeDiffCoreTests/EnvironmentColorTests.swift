import Testing
@testable import VibeDiffCore

struct EnvironmentColorTests {
    private func parts(_ line: String) -> [String] {
        EnvironmentFiles.spans(in: line[...]).map { span in
            let start = line.utf16.index(line.startIndex, offsetBy: span.utf16Range.lowerBound), end = line.utf16.index(line.startIndex, offsetBy: span.utf16Range.upperBound)
            return "\(span.kind) \(line[start..<end])"
        }
    }

    @Test func namesAndValues() {
        #expect(parts("API_URL=https://example.com/#top") == ["property API_URL", "string https://example.com/#top"])
        #expect(parts("export  PORT = 3000  # for now") == ["keyword export", "property PORT", "number 3000", "comment # for now"])
        #expect(parts("NAME=\"quán # cà phê\" # 2") == ["property NAME", "string \"quán # cà phê\"", "comment # 2"])
        #expect(parts("DEBUG=true") == ["property DEBUG", "keyword true"] && parts("EMPTY=") == ["property EMPTY"])
        #expect(parts("  # only a word=1") == ["comment # only a word=1"] && parts("no value").isEmpty && parts("").isEmpty)
    }

    @Test func whichFiles() {
        #expect([".env", "web/.env.local", "prod.env", ".env.example", ".env_sample", "web/.env-ci"].allSatisfy(EnvironmentFiles.isOne) && !["a.env.ts", "env.ts", "a/env", "deploy.env.sh"].contains(where: EnvironmentFiles.isOne))
        #expect([".prettierrc", "a/tsconfig.json", "x.jsonc"].allSatisfy { Language(path: $0) == .json } && Language(path: "a.lock") == nil)
    }
}
