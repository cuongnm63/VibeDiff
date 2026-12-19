import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiff

@Suite @MainActor
struct RecentProjectsTests {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/no-such-folder/\(name)") }

    @Test func theLatestComesFirstAndOnlyOnce() {
        let storage = MemoryStorage()
        let recent = RecentProjects(storage: storage)
        let start = Date(timeIntervalSince1970: 1_000)
        recent.note(url("a"), at: start)
        recent.note(url("b"), at: start + 1)
        recent.note(url("x/../a/"), at: start + 2)
        // Read back through another instance, as after a restart.
        let entries = RecentProjects(storage: storage).entries
        #expect(entries == [.init(path: "/no-such-folder/a", openedAt: start + 2), .init(path: "/no-such-folder/b", openedAt: start + 1)])
        recent.remove("/no-such-folder/a")
        #expect(recent.entries.map(\.name) == ["b"])
    }

    @Test func keepsFifty() {
        let recent = RecentProjects(storage: MemoryStorage())
        for index in 0..<60 { recent.note(url("\(index)")) }
        #expect(recent.entries.count == 50 && recent.entries.first?.name == "59")
    }

    @Test func takesOverTheSystemsListOnce() {
        let recent = RecentProjects(storage: MemoryStorage())
        recent.importOnce([url("a"), url("b"), url("a")])
        #expect(recent.entries.map(\.name) == ["a", "b"] && recent.entries.allSatisfy { $0.openedAt == nil })
        recent.clear()
        recent.importOnce([url("c")])
        #expect(recent.entries.isEmpty)
    }

    @Test func tellsWhichFoldersAreGone() async throws {
        let folder = try TemporaryFolder()
        let file = try folder.executable("file")
        #expect(await RecentProjects.missing([folder.url.path, file.path, "/no-such-folder"]) == [file.path, "/no-such-folder"])
    }
}
