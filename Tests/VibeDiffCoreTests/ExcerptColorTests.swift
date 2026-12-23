import Foundation
import Testing
@testable import VibeDiffCore

struct ExcerptColorTests {
    @Test func aLineHasTheColorsThatTheLinesAboveGiveIt() throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "/*\n const a = 1\n*/\nconst b = 2\n")
        let found = ExcerptColors.spans(of: repo.url("a.ts"), path: "a.ts", lines: [1: " const a = 1", 3: "const b = 2", 9: "gone"])
        #expect(found[1]?.map(\.kind) == [.comment] && found[3]?.first == TokenSpan(utf16Range: 0..<5, kind: .keyword) && found[9] == nil)
        // The file has another text there by now.
        #expect(ExcerptColors.spans(of: repo.url("a.ts"), path: "a.ts", lines: [3: "const c = 2"]).isEmpty)
        #expect(ExcerptColors.spans(of: repo.url("none.ts"), path: "none.ts", lines: [0: "a"]).isEmpty)
    }

    @Test func oneLineAloneHasColorsToo() {
        #expect(ExcerptColors.spans(ofLine: "const b = 2", path: "a.ts").first?.kind == .keyword)
        #expect(!ExcerptColors.spans(ofLine: "PORT=80", path: ".env").isEmpty && ExcerptColors.spans(ofLine: "text", path: "a.txt").isEmpty)
    }
}
