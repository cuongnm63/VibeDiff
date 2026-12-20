import Foundation
import Testing
@testable import VibeDiffCore

struct FileIconPackTests {
    private let pack = FileIconPack()

    @Test func namesEndingsAndFoldersHaveTheirOwn() {
        let other = pack.file("x.none")
        let web = ["a.tsx", "a.ts", "a.scss", "a.md", ".env", "package.json", ".nvmrc", "a.json", "a.css", "tsconfig.json", "Dockerfile", "a.test.ts", "a.png"]
        #expect(Set(web.map(pack.file)).union([other]).count == web.count + 1)
        #expect(pack.file("a.jsx") == pack.file("src/b.tsx") && pack.file(".env.local") == pack.file(".env") && pack.file("a.module.scss") == pack.file("a.scss"))
        // The whole name counts for more than its ending, also in capitals.
        #expect(pack.file("CLAUDE.md") != pack.file("a.md") && pack.file("README.md") != pack.file("a.md"))
        // Not taken for Angular or Nest.
        #expect(pack.file("cart.service.ts") == pack.file("cart.ts"))
        #expect(pack.file("app/tests/cart.tsx") != pack.file("app/cart.tsx"))
        #expect(pack.folder("src/components", isOpen: false) != pack.folder("src/anything", isOpen: false))
        #expect(pack.folder("src", isOpen: true) == pack.folder("src", isOpen: false) + 1)
    }

    @Test func everyIconIsADrawing() {
        for icon in 0..<pack.count { #expect(String(decoding: pack.drawing(icon, onDark: false), as: UTF8.self).hasSuffix("</svg>"), "\(icon)") }
        let readme = pack.file("README.md")
        #expect(pack.drawing(readme, onDark: true) != pack.drawing(readme, onDark: false))
    }
}
