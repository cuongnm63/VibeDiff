import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) struct GitClientTests {
    private func untracked(_ path: String) -> ChangedFile { ChangedFile(path: path, status: .added, isUntracked: true) }

    private func file(_ path: String, _ status: ChangedFile.Status, oldPath: String? = nil) -> ChangedFile {
        ChangedFile(path: path, oldPath: oldPath, status: status)
    }

    @Test func listsEveryKindOfChange() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        try repo.write("c.ts", "two\n")
        try repo.write("d.ts", "three\nfour\nfive\n")
        try repo.commitAll()

        try repo.write("a.ts", "changed\n")
        try repo.write("b.ts")
        try repo.git("add", "b.ts")
        try repo.remove("c.ts")
        try repo.git("mv", "d.ts", "e.ts")
        try repo.write("f.ts")

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [
            file("a.ts", .modified),
            file("b.ts", .added),
            file("c.ts", .deleted),
            file("e.ts", .renamed, oldPath: "d.ts"),
            untracked("f.ts"),
        ])
    }

    @Test func keepsSpacesAndVietnameseInPaths() async throws {
        let repo = try TemporaryRepo()
        try repo.write("seed.ts")
        try repo.commitAll()
        try repo.write("thư mục/tệp mới.ts")

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [untracked("thư mục/tệp mới.ts")])
    }

    @Test func skipsIgnoredFiles() async throws {
        let repo = try TemporaryRepo()
        try repo.write(".gitignore", "*.log\nbuild/\n")
        try repo.commitAll()
        try repo.write("debug.log")
        try repo.write("build/out.js")
        try repo.write("kept.ts")

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [untracked("kept.ts")])
    }

    @Test func worksWithoutCommits() async throws {
        let repo = try TemporaryRepo()
        try repo.write("new.ts")

        let client = try await GitClient.open(repo.root)
        let base = try await client.headRevision()
        #expect(base.count >= 40)
        #expect(try await client.changedFiles(since: base) == [untracked("new.ts")])
    }

    @Test func listsStagedFileWithoutCommits() async throws {
        let repo = try TemporaryRepo()
        try repo.write("new.ts")
        try repo.git("add", "new.ts")

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [file("new.ts", .added)])
    }

    @Test func listsConflictedFileOnce() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "base\n")
        try repo.commitAll()
        try repo.git("checkout", "-q", "-b", "other")
        try repo.write("a.ts", "other\n")
        try repo.commitAll()
        try repo.git("checkout", "-q", "main")
        try repo.write("a.ts", "main\n")
        try repo.commitAll()
        try repo.git("merge", "other", allowFailure: true)

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [ChangedFile(path: "a.ts", status: .modified, isConflicted: true)])
    }

    @Test func worksInsideWorktree() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        let worktree = repo.container.appendingPathComponent("wt")
        try repo.git("worktree", "add", "-q", "-b", "feature", worktree.path)
        try Data("changed\n".utf8).write(to: worktree.appendingPathComponent("a.ts"))
        try Data("x\n".utf8).write(to: worktree.appendingPathComponent("w.ts"))

        let client = try await GitClient.open(worktree)
        #expect(client.layout.root.path == worktree.path)
        #expect(client.layout.gitDirectory != client.layout.commonDirectory)
        #expect(client.layout.commonDirectory.path == repo.url(".git").path)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [file("a.ts", .modified), untracked("w.ts")])
    }

    @Test func openingSubfolderUsesRepoRoot() async throws {
        let repo = try TemporaryRepo()
        try repo.write("src/a.ts")
        try repo.write("top.ts")
        try repo.commitAll()
        try repo.write("src/a.ts", "changed\n")
        try repo.write("top.ts", "changed\n")

        let client = try await GitClient.open(repo.url("src"))
        #expect(client.layout.root.path == repo.root.path)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [file("src/a.ts", .modified), file("top.ts", .modified)])
    }

    @Test func reportsNonRepo() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vibediff-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        await #expect(throws: GitError.self) { try await GitClient.open(folder) }
    }

    @Test func ignoresUserConfigThatChangesOutput() async throws {
        let repo = try TemporaryRepo()
        try repo.write("src/a.ts")
        try repo.write("top.ts", "1\n2\n3\n4\n5\n")
        try repo.commitAll()
        try repo.git("config", "diff.relative", "true")
        try repo.git("config", "diff.renames", "false")
        try repo.write("src/a.ts", "changed\n")
        try repo.git("mv", "top.ts", "moved.ts")

        let client = try await GitClient.open(repo.url("src"))
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [file("moved.ts", .renamed, oldPath: "top.ts"), file("src/a.ts", .modified)])
    }

    @Test func handlesOutputLargerThanPipeBuffer() async throws {
        let repo = try TemporaryRepo()
        for i in 0..<3000 { try repo.write("dir/file-number-\(i).ts") }

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files.count == 3000)
    }

    @Test func reportsGitErrorMessage() async throws {
        let repo = try TemporaryRepo()
        let client = try await GitClient.open(repo.root)
        do {
            _ = try await client.run(["not-a-command"])
            Issue.record("expected a GitError")
        } catch let error as GitError {
            #expect(error.message.contains("not-a-command"))
            #expect(error.message == error.message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test func neverWritesIndex() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        var client = try await GitClient.open(repo.root)
        // Own scratch folder: other suites' copies in the shared temporary folder must not count here.
        client.scratchDirectory = repo.container
        let index = repo.url(".git/index")
        func modified() throws -> Date {
            try #require(FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date)
        }

        // A plain `git status` refreshes the stat cache, so it writes the index unless locks are disabled.
        try Data("content\n".utf8).write(to: repo.url("a.ts"))
        let before = try modified()
        _ = try await client.run(["status", "--porcelain"])
        #expect(try modified() == before)

        // `git diff` can rewrite a stat-dirty index whatever the environment says, and only some of the time.
        for _ in 0..<25 {
            try Data("content\n".utf8).write(to: repo.url("a.ts"))
            _ = try await client.changedFiles(since: client.headRevision())
            #expect(try modified() == before)
        }
        #expect(leftoverCopies(in: repo).isEmpty)
    }

    @Test func leavesNoIndexCopyBehind() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        var client = try await GitClient.open(repo.root)
        // Own scratch folder: other suites' copies in the shared temporary folder must not count here.
        client.scratchDirectory = repo.container

        _ = try await client.changedFiles(since: client.headRevision())
        #expect(leftoverCopies(in: repo).isEmpty)

        await #expect(throws: GitError.self) { try await client.changedFiles(since: "no-such-revision") }
        #expect(leftoverCopies(in: repo).isEmpty)
    }

    @Test func failsInsteadOfUsingRealIndexWhenCopyFails() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        var client = try await GitClient.open(repo.root)
        let index = repo.url(".git/index")
        let before = try #require(FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date)
        try Data("changed\n".utf8).write(to: repo.url("a.ts"))

        let readOnly = repo.container.appendingPathComponent("read-only")
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }
        client.scratchDirectory = readOnly
        await #expect(throws: GitError.self) { try await client.changedFiles(since: client.headRevision()) }

        #expect(try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date == before)
        #expect(leftoverCopies(in: repo).isEmpty)
    }

    @Test func worksWithSplitIndex() async throws {
        let repo = try TemporaryRepo()
        for name in ["a.ts", "b.ts", "c.ts"] { try repo.write(name) }
        try repo.commitAll()
        try repo.git("update-index", "--split-index")
        try repo.write("b.ts", "changed\n")
        try repo.write("new.ts")
        let gitFiles = try FileManager.default.contentsOfDirectory(atPath: repo.url(".git").path).sorted()
        #expect(gitFiles.contains { $0.hasPrefix("sharedindex.") })

        let client = try await GitClient.open(repo.root)
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [file("b.ts", .modified), untracked("new.ts")])
        #expect(try FileManager.default.contentsOfDirectory(atPath: repo.url(".git").path).sorted() == gitFiles)
    }

    @Test func worktreeLeavesItsIndexUntouched() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        let worktree = repo.container.appendingPathComponent("wt")
        try repo.git("worktree", "add", "-q", "-b", "feature", worktree.path)
        let client = try await GitClient.open(worktree)
        let index = client.layout.gitDirectory.appendingPathComponent("index")
        func modified() throws -> Date {
            try #require(FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date)
        }
        let before = try modified()
        for _ in 0..<10 {
            try Data("a\n".utf8).write(to: worktree.appendingPathComponent("a.ts"))
            _ = try await client.changedFiles(since: client.headRevision())
        }
        #expect(try modified() == before)
    }

    @Test func indexCopyKeepsTheTimestampsThatMakeEntriesRacy() async throws {
        let repo = try TemporaryRepo()
        try repo.git("config", "core.checkStat", "minimal")
        let past = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 100).rounded(.down))
        func setTime(_ path: URL) throws {
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: path.path)
        }
        try repo.write("f", "aaaa\n")
        try setTime(repo.url("f"))
        try repo.commitAll()
        // The entry is racy: its time is not older than the index file's.
        try setTime(repo.url(".git/index"))
        let handle = try FileHandle(forWritingTo: repo.url("f"))
        try handle.write(contentsOf: Data("bbbb\n".utf8))
        try handle.close()
        try setTime(repo.url("f"))

        var client = try await GitClient.open(repo.root)
        client.scratchDirectory = repo.container
        let files = try await client.changedFiles(since: client.headRevision())
        #expect(files == [file("f", .modified)])
    }

    @Test func searchFindsTrackedAndUntracked() async throws {
        let repo = try TemporaryRepo()
        try repo.write(".gitignore", "*.log\n")
        try repo.write("a.ts", "one\nlet total = 1\n")
        try repo.commitAll()
        try repo.write("src/b.ts", "total\n")
        try repo.write("debug.log", "total\n")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("total") == [
            SearchMatch(path: "a.ts", line: 2, text: "let total = 1"), SearchMatch(path: "src/b.ts", line: 1, text: "total"),
        ])
    }

    @Test func searchIsLiteral() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "a.b(1)\naxb(2)\na.b 3\n")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("a.b(") == [SearchMatch(path: "a.ts", line: 1, text: "a.b(1)")])
    }

    @Test func searchWithoutMatchIsEmpty() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("nowhere").isEmpty)
    }

    @Test func searchTextStartingWithDash() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.sh", "git grep -v x\nother\n--help\n")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("-v").map(\.line) == [1])
        #expect(try await client.search("--help").map(\.line) == [3])
    }

    @Test func searchSkipsBinary() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.bin", "x\u{0}total\n")
        try repo.write("a.ts", "total\n")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("total").map(\.path) == ["a.ts"])
    }

    @Test func baselineKeepsCommittedChanges() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        try repo.commitAll()
        let client = try await GitClient.open(repo.root)
        let opened = try await client.headRevision()
        try repo.write("a.ts", "two\n")
        try repo.commitAll()
        #expect(try await client.changedFiles(since: client.headRevision()).isEmpty)
        #expect(try await client.changedFiles(since: opened) == [file("a.ts", .modified)])
    }

    @Test func hasUnignoredPathsSeparatesIgnoredFromOthers() async throws {
        let repo = try TemporaryRepo()
        try repo.write(".gitignore", "dist/\n*.log\n")
        try repo.write("dist/tracked.js", "one\n")
        try repo.write("src/a.ts")
        try repo.git("add", "-A")
        try repo.git("add", "-f", "dist/tracked.js")
        try repo.git("commit", "-q", "-m", "initial")
        try repo.write("dist/new.js")
        let client = try await GitClient.open(repo.root)
        func check(_ paths: [String]) async -> Bool { await client.hasUnignoredPaths(paths.map { repo.url($0).path }) }

        #expect(await check(["dist/new.js"]) == false)
        #expect(await check(["dist/new.js", "dist/deep/er/x.js", "debug.log"]) == false)
        #expect(await check(["dist/new.js", "src/a.ts"]) == true)
        #expect(await check(["src/brand-new.ts"]) == true)
        // Tracked files count even inside an ignored folder.
        #expect(await check(["dist/tracked.js"]) == true)
        #expect(await check([".gitignore"]) == true)
        // A path outside the repository cannot be judged: refresh.
        #expect(await client.hasUnignoredPaths(["/somewhere/else.ts"]) == true)
    }

    @Test func readingNeverRunsAHookOfTheRepository() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        try repo.write("same.ts", "same\n")
        try repo.commitAll()
        let trace = repo.container.appendingPathComponent("hook-ran")
        let names = ["post-index-change", "fsmonitor-watchman", "post-checkout", "reference-transaction", "pre-auto-gc"]
        for name in names {
            let hook = repo.url(".git/hooks/\(name)")
            try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\necho \(name) >> '\(trace.path)'\n".utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }
        // Set by the repository, which must not win either.
        try repo.git("config", "core.hooksPath", repo.url(".git/hooks").path)
        // Git 2.54 also takes hooks from the settings, wherever `core.hooksPath` points.
        try repo.git("config", "hook.mine.event", "post-index-change")
        try repo.git("config", "hook.mine.command", "echo from-settings >> '\(trace.path)'")

        let client = try await GitClient.open(repo.root)
        for round in 0..<5 {
            try repo.write("a.ts", "round \(round)\n")
            // Saved without a change: git then updates its index, here the copy of it.
            try repo.write("same.ts", "same\n")
            let base = try await client.headRevision()
            for file in try await client.changedFiles(since: base) { _ = try await client.load(file, since: base) }
            _ = try await client.search("round")
            _ = await client.hasUnignoredPaths([repo.url("a.ts").path])
        }
        let ran = (try? String(contentsOf: trace, encoding: .utf8)) ?? ""
        #expect(ran == "")
    }

    /// `core.precomposeunicode` is missing or false in a repository made on another system or by another program.
    @Test func accentedNamesAndSearchesWorkWhateverTheRepositorySays() async throws {
        let repo = try TemporaryRepo()
        let name = "thư mục/tệp.txt"
        try repo.write(name, "một\nchệ\n")
        try repo.write("ghi-chú.log", "chệ\n")
        try repo.write(".gitignore", "*.log\n")
        try repo.git("add", "-A")
        try repo.git("add", "-f", "ghi-chú.log")
        try repo.git("commit", "-q", "-m", "initial")
        try repo.git("config", "core.precomposeunicode", "false")
        try repo.write(name, "một\nchệ hai\n")
        try repo.write("mới.txt", "ba\n")

        let client = try await GitClient.open(repo.root)
        let base = try await client.headRevision()
        let files = try await client.changedFiles(since: base)
        #expect(files.map(\.path) == ["mới.txt", name])
        #expect(files == [untracked("mới.txt"), file(name, .modified)])
        guard case .diff(let diff) = try await client.load(file(name, .modified), since: base) else {
            Issue.record("no diff")
            return
        }
        #expect(diff.hunks == [Hunk(old: 1..<2, new: 1..<2)])
        #expect(try await client.search("chệ").map(\.path) == ["ghi-chú.log", name])
    }

    private func leftoverCopies(in repo: TemporaryRepo) -> [String] {
        let inRepo = (try? FileManager.default.contentsOfDirectory(atPath: repo.url(".git").path)) ?? []
        let inTemp = (try? FileManager.default.contentsOfDirectory(at: repo.container, includingPropertiesForKeys: nil)) ?? []
        return inRepo.filter { $0.hasPrefix("vibediff-index") } + inTemp.map(\.lastPathComponent).filter { $0.hasPrefix("vibediff-index") }
    }

    @Test func filtersWatchedPaths() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        let layout = try await GitClient.open(repo.root).layout
        let r = repo.root
        #expect(layout.isRelevant(r.appendingPathComponent("src/a.ts").path))
        #expect(layout.isRelevant(r.appendingPathComponent(".git/HEAD").path))
        #expect(layout.isRelevant(r.appendingPathComponent(".git/index").path))
        #expect(layout.isRelevant(r.appendingPathComponent(".git/packed-refs").path))
        #expect(layout.isRelevant(r.appendingPathComponent(".git/refs/heads/x").path))
        #expect(layout.isRelevant(r.appendingPathComponent(".git/MERGE_HEAD").path))
        #expect(layout.isRelevant(r.appendingPathComponent(".git/rebase-merge").path))
        #expect(!layout.isRelevant(r.appendingPathComponent(".git/rebase-merge/done").path))
        #expect(!layout.isRelevant(r.appendingPathComponent(".git/index.lock").path))
        #expect(!layout.isRelevant(r.appendingPathComponent(".git/objects/ab").path))
        #expect(!layout.isRelevant(r.appendingPathComponent("node_modules/x/y.js").path))
        #expect(!layout.isRelevant(r.appendingPathComponent("packages/a/node_modules/x.js").path))
        #expect(!layout.isRelevant(r.deletingLastPathComponent().appendingPathComponent("repo2/src/a.ts").path))
    }

    @Test func filtersWatchedPathsInWorktree() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts")
        try repo.commitAll()
        let worktree = repo.container.appendingPathComponent("wt")
        try repo.git("worktree", "add", "-q", "-b", "feature", worktree.path)

        let layout = try await GitClient.open(worktree).layout
        let git = layout.gitDirectory
        let common = layout.commonDirectory
        #expect(layout.isRelevant(worktree.appendingPathComponent("src/a.ts").path))
        #expect(layout.isRelevant(git.appendingPathComponent("HEAD").path))
        #expect(layout.isRelevant(git.appendingPathComponent("index").path))
        #expect(layout.isRelevant(common.appendingPathComponent("packed-refs").path))
        #expect(layout.isRelevant(common.appendingPathComponent("refs/heads/x").path))
        #expect(!layout.isRelevant(git.appendingPathComponent("index.lock").path))
        #expect(!layout.isRelevant(common.appendingPathComponent("objects/ab").path))
        #expect(!layout.isRelevant(common.appendingPathComponent("refs/heads/x.lock").path))
        #expect(!layout.isRelevant(worktree.appendingPathComponent("node_modules/x.js").path))
    }
}
