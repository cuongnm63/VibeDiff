import Foundation
import Testing
@testable import VibeDiffCore

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

@Suite(.serialized) struct FileDiffTests {
    private func numbered(_ count: Int, replacing replaced: [Int: String] = [:]) -> String {
        (1...count).map { (replaced[$0] ?? "line \($0)") + "\n" }.joined()
    }

    private func client(_ repo: TemporaryRepo) async throws -> GitClient {
        // Own scratch folder: GitClientTests scan the shared temporary directory for leftover index copies.
        var client = try await GitClient.open(repo.root)
        client.scratchDirectory = repo.container
        return client
    }

    private func changed(_ client: GitClient, _ path: String) async throws -> ChangedFile {
        let files = try await client.changedFiles(since: client.headRevision())
        return try #require(files.first { $0.path == path })
    }

    private func diff(_ client: GitClient, _ path: String) async throws -> FileDiff {
        let file = try await changed(client, path)
        guard case .diff(let diff) = try await client.load(file, since: client.headRevision()) else {
            Issue.record("Expected a diff for \(path)")
            throw CancellationError()
        }
        return diff
    }

    private func message(_ client: GitClient, _ path: String) async throws -> String? {
        let file = try await changed(client, path)
        guard case .message(let text) = try await client.load(file, since: client.headRevision()) else { return nil }
        return text
    }

    @Test func buildsRowsAroundChange() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(20))
        try repo.commitAll()
        try repo.write("a.ts", numbered(20, replacing: [10: "changed"]))

        let result = try await diff(client(repo), "a.ts")
        #expect(result.hunks == [Hunk(old: 9..<10, new: 9..<10)])
        #expect(result.unifiedRows(expanded: []) == [
            .fold(id: 0, count: 6),
            .context(old: 6, new: 6), .context(old: 7, new: 7), .context(old: 8, new: 8),
            .removed(old: 9), .added(new: 9),
            .context(old: 10, new: 10), .context(old: 11, new: 11), .context(old: 12, new: 12),
            .fold(id: 13, count: 7),
        ])
    }

    @Test func expandsFold() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(20))
        try repo.commitAll()
        try repo.write("a.ts", numbered(20, replacing: [10: "changed"]))

        let rows = try await diff(client(repo), "a.ts").unifiedRows(expanded: [0])
        #expect(Array(rows.prefix(6)) == (0..<6).map { DiffRow.context(old: $0, new: $0) })
        #expect(rows.count == 15)
        #expect(rows.last == .fold(id: 13, count: 7))
    }

    @Test func handlesPureInsertAndDelete() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(10))
        try repo.commitAll()
        var lines = numbered(10).split(separator: "\n").map(String.init)
        lines.remove(at: 0)
        lines.insert(contentsOf: ["x", "y"], at: 4)
        try repo.write("a.ts", lines.joined(separator: "\n") + "\n")

        let result = try await diff(client(repo), "a.ts")
        #expect(result.hunks == [Hunk(old: 0..<1, new: 0..<0), Hunk(old: 5..<5, new: 4..<6)])
        #expect(result.unifiedRows(expanded: []) == [
            .removed(old: 0),
            .context(old: 1, new: 0), .context(old: 2, new: 1), .context(old: 3, new: 2), .context(old: 4, new: 3),
            .added(new: 4), .added(new: 5),
            .context(old: 5, new: 6), .context(old: 6, new: 7), .context(old: 7, new: 8),
            .fold(id: 9, count: 2),
        ])
    }

    @Test func addedAndDeletedFiles() async throws {
        let repo = try TemporaryRepo()
        try repo.write("gone.ts", "one\ntwo\n")
        try repo.commitAll()
        try repo.remove("gone.ts")
        try repo.write("new.ts", "a\nb\nc\n")

        let client = try await client(repo)
        #expect(try await diff(client, "new.ts").unifiedRows(expanded: []) == [.added(new: 0), .added(new: 1), .added(new: 2)])
        #expect(try await diff(client, "gone.ts").unifiedRows(expanded: []) == [.removed(old: 0), .removed(old: 1)])
    }

    @Test func ignoresLineEndingStyle() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(20))
        try repo.commitAll()
        try repo.git("config", "core.autocrlf", "true")
        let crlf = numbered(20, replacing: [10: "changed"]).replacingOccurrences(of: "\n", with: "\r\n")
        try crlf.write(to: repo.url("a.ts"), atomically: true, encoding: .utf8)

        let rows = try await diff(client(repo), "a.ts").unifiedRows(expanded: [])
        #expect(rows.contains(.removed(old: 9)) && rows.contains(.added(new: 9)))
        #expect(rows.count == 10)
    }

    @Test func modeChangeHasNoHunks() async throws {
        let repo = try TemporaryRepo()
        try repo.write("run.sh", "one\ntwo\nthree\n")
        try repo.commitAll()
        try repo.git("update-index", "--chmod=+x", "run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.url("run.sh").path)

        let result = try await diff(client(repo), "run.sh")
        #expect(result.hunks.isEmpty)
        #expect(result.unifiedRows(expanded: []) == [.fold(id: 0, count: 3)])
        #expect(result.unifiedRows(expanded: [0]).count == 3)
    }

    @Test func showsHiddenSingleLineInsteadOfFold() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(8))
        try repo.commitAll()
        try repo.write("a.ts", numbered(8, replacing: [5: "changed"]))

        let rows = try await diff(client(repo), "a.ts").unifiedRows(expanded: [])
        #expect(rows.first == .context(old: 0, new: 0))
        #expect(rows.count == 8 + 1)
    }

    @Test func mergesNearbyHunksIntoOneSection() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(30))
        try repo.commitAll()
        try repo.write("a.ts", numbered(30, replacing: [5: "x", 12: "y"]))

        let rows = try await diff(client(repo), "a.ts").unifiedRows(expanded: [])
        #expect(rows.first == .context(old: 0, new: 0))
        #expect(rows.filter { if case .fold = $0 { true } else { false } } == [.fold(id: 15, count: 15)])
        #expect(rows.contains(.context(old: 6, new: 6)) && rows.contains(.context(old: 10, new: 10)))
    }

    @Test func handlesMissingFinalNewline() {
        #expect(TextLines("a\nb").count == 2)
        #expect(TextLines("a\nb\n").count == 2)
        #expect(TextLines("").count == 0)
        #expect(TextLines("\n").count == 1)
        #expect(TextLines("a\n\nb").count == 3)
        #expect(TextLines("a\nb")[1] == "b")
    }

    @Test func splitsOnLineFeedAndCarriageReturnLineFeedOnly() {
        let lines = TextLines("a\r\nb\rc\r\n\r\nd\n")
        #expect(lines.count == 4)
        #expect(lines[0] == "a")
        #expect(lines[1] == "b\rc")
        #expect(lines[2] == "")
        #expect(lines[3] == "d")
    }

    @Test func indexesLinesWithMultibyteCharacters() {
        let lines = TextLines("Xin chào\n日本語\n🙂 ok\n")
        #expect(lines.count == 3)
        #expect(lines[0] == "Xin chào")
        #expect(lines[1] == "日本語")
        #expect(lines[2] == "🙂 ok")
        #expect(lines.text == "Xin chào\n日本語\n🙂 ok\n")
    }

    @Test func readsLinesByIndexInConstantTime() {
        let lines = TextLines(String(repeating: "let value = 42 // héllo\n", count: 80_000))
        let start = ContinuousClock.now
        var total = 0
        for index in 0..<lines.count { total += lines[index].utf8.count }
        #expect(total == 80_000 * 24)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func decodesNonUTF8() {
        guard case .text(let lines) = FileContent.decode(Data([0x63, 0x61, 0x66, 0xE9, 0x0A])) else {
            Issue.record("Expected text")
            return
        }
        #expect(lines[0].hasPrefix("caf"))
    }

    @Test func decodesUTF8WithBOMAndUTF16() {
        guard case .text(let utf8) = FileContent.decode(Data([0xEF, 0xBB, 0xBF] + Array("xin chào\n".utf8))) else {
            Issue.record("Expected text")
            return
        }
        #expect(utf8[0] == "xin chào")

        let utf16 = Data([0xFF, 0xFE]) + "hi\nthere\n".data(using: .utf16LittleEndian)!
        guard case .text(let wide) = FileContent.decode(utf16) else {
            Issue.record("Expected text")
            return
        }
        #expect(wide.count == 2)
        #expect(wide[0] == "hi")
    }

    @Test func rejectsBinaryAndLargeData() {
        #expect(FileContent.decode(Data([0x61, 0x00, 0x62])) == .binary)
        let limit = 2 * 1024 * 1024
        if case .tooLarge = FileContent.decode(Data(repeating: 0x61, count: limit)) { Issue.record("Exactly 2 MB is allowed") }
        #expect(FileContent.decode(Data(repeating: 0x61, count: limit + 1)) == .tooLarge(bytes: limit + 1))
    }

    @Test func rejectsBinaryLargeAndSymlink() throws {
        let repo = try TemporaryRepo()
        try Data([0x61, 0x00]).write(to: repo.url("zero.bin"))
        try Data(repeating: 0x61, count: 2 * 1024 * 1024 + 1).write(to: repo.url("big.txt"))
        try repo.write("real.txt")
        try FileManager.default.createSymbolicLink(at: repo.url("link.txt"), withDestinationURL: repo.url("real.txt"))
        try FileManager.default.createDirectory(at: repo.url("folder"), withIntermediateDirectories: true)

        #expect(try FileContent.load(repo.url("zero.bin")) == .binary)
        #expect(try FileContent.load(repo.url("big.txt")) == .tooLarge(bytes: 2 * 1024 * 1024 + 1))
        #expect(try FileContent.load(repo.url("link.txt")) == .notAFile)
        #expect(try FileContent.load(repo.url("folder")) == .notAFile)
        #expect(try FileContent.load(repo.url("real.txt")) == .text(TextLines("content\n")))
        #expect(throws: (any Error).self) { try FileContent.load(repo.url("missing.txt")) }
    }

    @Test func showsMessagesForUnreadableFiles() async throws {
        let repo = try TemporaryRepo()
        try repo.write("seed.txt")
        try repo.commitAll()
        try Data([0x61, 0x00]).write(to: repo.url("zero.bin"))
        try Data(repeating: 0x61, count: 3 * 1024 * 1024).write(to: repo.url("big.txt"))
        try FileManager.default.createSymbolicLink(at: repo.url("link.txt"), withDestinationURL: repo.url("seed.txt"))

        let client = try await client(repo)
        #expect(try await message(client, "zero.bin") == "Binary file")
        #expect(try await message(client, "big.txt")?.hasPrefix("File is too large to show (") == true)
        #expect(try await message(client, "link.txt") == "Not a regular file")
    }

    @Test func showsMessageWhenOldVersionIsBinary() async throws {
        let repo = try TemporaryRepo()
        try Data([0x61, 0x00]).write(to: repo.url("a.dat"))
        try repo.commitAll()
        try repo.write("a.dat", "now text\n")

        #expect(try await message(client(repo), "a.dat") == "Binary file")
    }

    @Test func followsRenames() async throws {
        let repo = try TemporaryRepo()
        try repo.write("old.ts", numbered(10))
        try repo.commitAll()
        try repo.git("mv", "old.ts", "new.ts")
        try repo.write("new.ts", numbered(10, replacing: [5: "changed"]))

        let result = try await diff(client(repo), "new.ts")
        #expect(result.hunks == [Hunk(old: 4..<5, new: 4..<5)])
    }

    @Test func retriesWhenFileChangesMidway() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(20))
        try repo.commitAll()
        try repo.write("a.ts", numbered(20, replacing: [10: "changed"]))

        let client = try await client(repo)
        let file = try await changed(client, "a.ts")
        let calls = Counter()
        let loaded = try await client.load(file, since: client.headRevision()) { url in
            calls.next() == 1 ? .text(TextLines("partial\n")) : try FileContent.load(url)
        }
        guard case .diff(let result) = loaded else {
            Issue.record("Expected a diff")
            return
        }
        #expect(result.hunks == [Hunk(old: 9..<10, new: 9..<10)])
        #expect(result.new.count == 20)
    }

    @Test func buildsOneHunkWhenGitHunksNeverMatch() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(20))
        try repo.commitAll()
        try repo.write("a.ts", numbered(20, replacing: [10: "changed"]))

        let client = try await client(repo)
        let file = try await changed(client, "a.ts")
        let calls = Counter()
        let snapshot = numbered(20, replacing: [5: "x", 12: "y"])
        let loaded = try await client.load(file, since: client.headRevision()) { _ in
            _ = calls.next()
            return .text(TextLines(snapshot))
        }
        guard case .diff(let result) = loaded else {
            Issue.record("Expected a diff")
            return
        }
        #expect(result.hunks == [Hunk(old: 4..<12, new: 4..<12)])
        #expect(result.isConsistent)
        #expect(calls.next() == 4)
    }

    @Test func showsMessageWhenFileIsNeverReadable() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(5))
        try repo.commitAll()
        try repo.write("a.ts", numbered(5, replacing: [2: "changed"]))

        let client = try await client(repo)
        let file = try await changed(client, "a.ts")
        let loaded = try await client.load(file, since: client.headRevision()) { _ in throw POSIXError(.ENOENT) }
        #expect(loaded == .message("This file keeps changing. Its diff could not be read."))
    }

    @Test func diffsFileRemovedFromIndexButStillOnDisk() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(10))
        try repo.commitAll()
        try repo.git("rm", "--cached", "-q", "a.ts")
        try repo.write("a.ts", numbered(10, replacing: [4: "changed"]))

        let result = try await diff(client(repo), "a.ts")
        #expect(result.hunks == [Hunk(old: 3..<4, new: 3..<4)])
    }

    @Test func diffsModifiedUTF16File() async throws {
        let repo = try TemporaryRepo()
        func utf16(_ text: String) -> Data { Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)! }
        try utf16(numbered(10)).write(to: repo.url("w.txt"))
        try repo.commitAll()
        try utf16(numbered(10, replacing: [3: "changed"])).write(to: repo.url("w.txt"))

        let result = try await diff(client(repo), "w.txt")
        #expect(result.hunks == [Hunk(old: 2..<3, new: 2..<3)])
        #expect(result.new[2] == "changed")
    }

    @Test func treatsPathsLiterally() async throws {
        let repo = try TemporaryRepo()
        for name in ["pages/[id].tsx", "pages/i.tsx", "pages/d.tsx", "a*b.ts", "axxb.ts", ":odd.ts"] {
            try repo.write(name, numbered(10))
        }
        try repo.commitAll()
        try repo.write("pages/[id].tsx", numbered(10, replacing: [2: "bracket"]))
        try repo.write("pages/i.tsx", numbered(10, replacing: [6: "letter"]))
        try repo.write("a*b.ts", numbered(10, replacing: [3: "star"]))
        try repo.write("axxb.ts", numbered(10, replacing: [8: "other"]))
        try repo.write(":odd.ts", numbered(10, replacing: [9: "colon"]))

        let client = try await client(repo)
        #expect(try await diff(client, "pages/[id].tsx").hunks == [Hunk(old: 1..<2, new: 1..<2)])
        #expect(try await diff(client, "pages/i.tsx").hunks == [Hunk(old: 5..<6, new: 5..<6)])
        #expect(try await diff(client, "a*b.ts").hunks == [Hunk(old: 2..<3, new: 2..<3)])
        #expect(try await diff(client, ":odd.ts").hunks == [Hunk(old: 8..<9, new: 8..<9)])
    }

    @Test func showsNotAFileForSubmodulesAndFormerSymlinks() async throws {
        let source = try TemporaryRepo()
        try source.write("lib.txt", "one\n")
        try source.commitAll()
        let repo = try TemporaryRepo()
        try repo.write("real.txt", "content\n")
        try FileManager.default.createSymbolicLink(at: repo.url("link.txt"), withDestinationURL: repo.url("real.txt"))
        try repo.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", source.root.path, "sub")
        try repo.commitAll()
        try TemporaryRepo.git(["config", "user.name", "Test User"], in: repo.url("sub"))
        try repo.write("sub/lib.txt", "two\n")
        try TemporaryRepo.git(["-c", "user.name=Test User", "-c", "user.email=test@example.com", "commit", "-q", "-a", "-m", "next"], in: repo.url("sub"))
        try repo.remove("link.txt")
        try repo.write("link.txt", "now a file\n")

        let client = try await client(repo)
        #expect(try await message(client, "sub") == "Not a regular file")
        #expect(try await message(client, "link.txt") == "Not a regular file")
    }

    @Test func keepsTextContiguous() {
        let bridged = NSMutableString(string: "héllo\nwörld\n") as String
        let lines = TextLines(bridged)
        #expect(lines.text.utf8.withContiguousStorageIfAvailable { _ in true } == true)
        #expect(lines[1] == "wörld")
    }

    @Test func retriesWhenFileVanishesWithoutBeingDeleted() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", numbered(5))
        try repo.commitAll()
        try repo.write("a.ts", numbered(5, replacing: [2: "changed"]))

        let client = try await client(repo)
        let file = try await changed(client, "a.ts")
        let calls = Counter()
        let loaded = try await client.load(file, since: client.headRevision()) { url in
            if calls.next() == 1 { throw POSIXError(.ENOENT) }
            return try FileContent.load(url)
        }
        guard case .diff = loaded else {
            Issue.record("Expected a diff")
            return
        }
    }

    @Test func jumpsBetweenChangeBlocks() {
        let rows: [DiffRow] = [
            .context(old: 0, new: 0), .removed(old: 1), .removed(old: 2), .added(new: 1),
            .context(old: 3, new: 2), .fold(id: 3, count: 9), .context(old: 13, new: 12), .added(new: 13),
            .added(new: 14), .context(old: 14, new: 15),
        ]
        var visited: [Int] = []
        var position = -1
        while let next = FileDiff.nextChange(in: rows, after: position) {
            visited.append(next)
            position = next
        }
        #expect(visited == [1, 7])
        #expect(FileDiff.nextChange(in: rows, after: 7) == nil)

        var backwards: [Int] = []
        position = rows.count
        while let previous = FileDiff.previousChange(in: rows, before: position) {
            backwards.append(previous)
            position = previous
        }
        #expect(backwards == [7, 1])
        #expect(FileDiff.previousChange(in: rows, before: 1) == nil)
        #expect(FileDiff.nextChange(in: [.context(old: 0, new: 0)], after: -1) == nil)
        #expect(FileDiff.previousChange(in: [], before: 0) == nil)
    }

    private func text(_ lines: [String]) -> TextLines { TextLines(lines.map { $0 + "\n" }.joined()) }

    private func change(removed: Int, added: Int) -> FileDiff {
        let old = ["a"] + (0..<removed).map { "old \($0)" } + ["z"]
        let new = ["a"] + (0..<added).map { "new \($0)" } + ["z"]
        return FileDiff(old: text(old), new: text(new), hunks: [Hunk(old: 1..<(1 + removed), new: 1..<(1 + added))])
    }

    @Test func pairsChangedLines() {
        #expect(change(removed: 1, added: 3).splitRows(expanded: []) == [
            SplitRow(left: 0, right: 0, kind: .context),
            SplitRow(left: 1, right: 1, kind: .changed),
            SplitRow(left: nil, right: 2, kind: .changed),
            SplitRow(left: nil, right: 3, kind: .changed),
            SplitRow(left: 2, right: 4, kind: .context),
        ])
    }

    @Test func moreRemovedThanAddedLinesLeaveTheRightSideEmpty() {
        #expect(change(removed: 3, added: 1).splitRows(expanded: []) == [
            SplitRow(left: 0, right: 0, kind: .context),
            SplitRow(left: 1, right: 1, kind: .changed),
            SplitRow(left: 2, right: nil, kind: .changed),
            SplitRow(left: 3, right: nil, kind: .changed),
            SplitRow(left: 4, right: 2, kind: .context),
        ])
    }

    @Test func splitRowsFoldTheSameLinesAsUnifiedRows() {
        let old = (0..<40).map { "line \($0)" }
        var new = old
        new[0] = "first"
        new[20] = "middle"
        new[39] = "last"
        let diff = FileDiff(old: text(old), new: text(new), hunks: [0, 20, 39].map { Hunk(old: $0..<($0 + 1), new: $0..<($0 + 1)) })
        func folds(_ rows: [DiffRow]) -> [DiffRow] { rows.filter { if case .fold = $0 { true } else { false } } }
        let rows = diff.splitRows(expanded: [])
        #expect(rows.first == SplitRow(left: 0, right: 0, kind: .changed))
        #expect(rows.last == SplitRow(left: 39, right: 39, kind: .changed))
        #expect(rows.contains(SplitRow(left: nil, right: nil, kind: .fold(id: 4, count: 13))))
        #expect(folds(diff.rows(in: .split, expanded: [])) == folds(diff.rows(in: .unified, expanded: [])))
        #expect(diff.splitRows(expanded: [4]).count == rows.count + 12)
        #expect(folds(diff.rows(in: .split, expanded: [4])) == folds(diff.rows(in: .unified, expanded: [4])))
    }

    @Test func oneRowTypeServesTheThreeModes() {
        let diff = change(removed: 2, added: 1)
        #expect(diff.rows(in: .unified, expanded: []) == diff.unifiedRows(expanded: []))
        #expect(diff.rows(in: .full, expanded: []) == diff.fullRows())
        #expect(diff.rows(in: .split, expanded: []) == [
            .context(old: 0, new: 0), .changed(old: 1, new: 1), .removed(old: 2), .context(old: 3, new: 2),
        ])
    }

    @Test func fullRowsHaveNoRemovedLines() {
        let diff = change(removed: 2, added: 3)
        #expect(diff.fullRows() == [
            .context(old: 0, new: 0), .added(new: 1), .added(new: 2), .added(new: 3), .context(old: 3, new: 4),
        ])
        let old = (0..<100).map { "line \($0)" }
        let shorter = FileDiff(old: text(old), new: text(Array(old[5...])), hunks: [Hunk(old: 0..<5, new: 0..<0)])
        #expect(shorter.fullRows().count == shorter.new.count)
        #expect(shorter.fullRows().first == .context(old: 5, new: 0))
        #expect(shorter.fullRows().last == .context(old: 99, new: 94))
    }

    @Test func fullRowsOfADeletedFileShowTheOldFile() {
        let diff = FileDiff(old: text(["a", "b"]), new: TextLines(""), hunks: [Hunk(old: 0..<2, new: 0..<0)])
        #expect(diff.fullRows() == [.removed(old: 0), .removed(old: 1)])
        #expect(diff.deletions.isEmpty && diff.deletionMarks.isEmpty)
        #expect(diff.splitRows(expanded: []).allSatisfy { $0.right == nil && $0.kind == .changed })
    }

    @Test func emptyFileHasNoRowsInAnyMode() {
        let diff = FileDiff(old: TextLines(""), new: TextLines(""), hunks: [])
        for mode in DiffMode.allCases { #expect(diff.rows(in: mode, expanded: []).isEmpty) }
        let added = FileDiff(old: TextLines(""), new: text(["a"]), hunks: [Hunk(old: 0..<0, new: 0..<1)])
        #expect(added.splitRows(expanded: []) == [SplitRow(left: nil, right: 0, kind: .changed)])
        #expect(added.fullRows() == [.added(new: 0)])
    }

    @Test func missingFinalNewlineAndCarriageReturnsKeepTheRows() {
        let diff = FileDiff(old: TextLines("a\r\nb"), new: TextLines("a\r\nB\r\n"), hunks: [Hunk(old: 1..<2, new: 1..<2)])
        #expect(diff.rows(in: .split, expanded: []) == [.context(old: 0, new: 0), .changed(old: 1, new: 1)])
        #expect(diff.fullRows() == [.context(old: 0, new: 0), .added(new: 1)])
        #expect(diff.line(of: .changed(old: 1, new: 1), in: .old) == "b")
        #expect(diff.line(of: .changed(old: 1, new: 1), in: .new) == "B")
    }

    @Test func deletionsAreTheBoundariesWhereOnlyLinesWereRemoved() {
        let old = (0..<12).map { "line \($0)" }
        let new = ["line 1", "line 2", "line 3", "changed 4", "line 7", "line 8", "line 9", "line 10"]
        let diff = FileDiff(old: text(old), new: text(new), hunks: [
            Hunk(old: 0..<1, new: 0..<0), Hunk(old: 4..<7, new: 3..<4), Hunk(old: 11..<12, new: 8..<8),
        ])
        #expect(diff.deletions == [0, 8])
        // The block that replaced three lines with one lost two lines as well, below its added line.
        #expect(diff.deletionMarks == [0, 4, 8])
        #expect(change(removed: 2, added: 3).deletionMarks.isEmpty && change(removed: 2, added: 2).deletionMarks.isEmpty)
    }

    @Test func pairsLinesOfTheSameBlockOnly() {
        let diff = FileDiff(old: text(["a", "b", "c", "d", "e"]), new: text(["A", "b", "c", "D", "E", "F"]),
                            hunks: [Hunk(old: 0..<1, new: 0..<1), Hunk(old: 3..<5, new: 3..<6)])
        #expect(diff.pair(of: 0, on: .old) == 0)
        #expect(diff.pair(of: 4, on: .old) == 4)
        #expect(diff.pair(of: 4, on: .new) == 4)
        #expect(diff.pair(of: 5, on: .new) == nil)
        #expect(diff.pair(of: 1, on: .old) == nil)
        #expect(change(removed: 3, added: 1).pair(of: 2, on: .old) == nil)
        #expect(change(removed: 3, added: 0).pair(of: 1, on: .old) == nil)
    }
}
