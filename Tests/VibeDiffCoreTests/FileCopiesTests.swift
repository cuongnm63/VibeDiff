import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite struct FileCopiesTests {
    @Test func copiesNeverReplaceAnything() throws {
        let folder = try TemporaryFolder(), manager = FileManager.default, root = folder.url, src = root.appendingPathComponent("src")
        try manager.createDirectory(at: src.appendingPathComponent("deep"), withIntermediateDirectories: true)
        for name in ["a.test.ts", ".env", "src/deep/b.ts"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        let file = root.appendingPathComponent("a.test.ts"), hidden = root.appendingPathComponent(".env")
        #expect(try FileCopies.copy([file, src.appendingPathComponent("deep")], into: root).map(\.lastPathComponent) == ["a.test copy.ts", "deep"])
        #expect(try FileCopies.copy([file, hidden, src], into: root).map(\.lastPathComponent) == ["a.test copy 2.ts", ".env copy", "src copy"])
        #expect(try String(contentsOf: root.appendingPathComponent("src copy/deep/b.ts"), encoding: .utf8) == "src/deep/b.ts")
        #expect(throws: FileCopies.IntoItself.self) { try FileCopies.copy([file, src], into: src.appendingPathComponent("deep")) }
        #expect(try manager.contentsOfDirectory(atPath: src.appendingPathComponent("deep").path) == ["b.ts"])
    }

    @Test func movingKeepsWhatIsThere() throws {
        let folder = try TemporaryFolder(), manager = FileManager.default, root = folder.url, src = root.appendingPathComponent("src")
        try manager.createDirectory(at: src, withIntermediateDirectories: true)
        for name in ["a.ts", "src/a.ts"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        #expect(try FileCopies.move([root.appendingPathComponent("a.ts"), src.appendingPathComponent("a.ts")], into: src).map(\.lastPathComponent) == ["a copy.ts", "a.ts"])
        #expect(try manager.contentsOfDirectory(atPath: root.path) == ["src"])
        #expect(try String(contentsOf: src.appendingPathComponent("a.ts"), encoding: .utf8) == "src/a.ts")
        #expect(throws: FileCopies.IntoItself.self) { try FileCopies.move([src], into: src) }
    }
}
