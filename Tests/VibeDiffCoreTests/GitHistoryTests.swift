import Foundation
import Testing
@testable import VibeDiffCore

struct CommitGraphTests {
    @Test func aBranchAndItsMerge() {
        var graph = CommitGraph()
        // m merges b into a; both come from o.
        #expect(graph.add("m", parents: ["a", "b"]) == .init(lane: 0, passing: [], above: [], below: [0, 1]))
        #expect(graph.add("b", parents: ["o"]) == .init(lane: 1, passing: [0], above: [1], below: [1]))
        #expect(graph.add("a", parents: ["o"]) == .init(lane: 0, passing: [1], above: [0], below: [1]))
        #expect(graph.add("o", parents: []) == .init(lane: 1, passing: [], above: [1], below: []))
        #expect(graph.add("other", parents: []).lane == 0)
    }
}

@Suite(.serialized) struct GitHistoryTests {
    private let environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_GLOBAL": "/dev/null"]

    /// First, Second (renames a.ts and changes line 2), Side on another branch, the merge of it, Third (adds a line at the top).
    private func opened() async throws -> (TemporaryRepo, GitClient) {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\ntwo\nthree\nfour\nfive\nsix\n")
        try repo.commitAll("First")
        try repo.git("switch", "-q", "-c", "side")
        try repo.write("side.ts")
        try repo.commitAll("Side")
        try repo.git("switch", "-q", "main")
        try repo.git("mv", "a.ts", "b.ts")
        try repo.write("b.ts", "one\nTWO\nthree\nfour\nfive\nsix\n")
        try repo.commitAll("Second\n\nIt shouts.")
        try repo.git("merge", "-q", "--no-ff", "-m", "Merge side", "side")
        try repo.write("b.ts", "zero\none\nTWO\nthree\nfour\nfive\nsix\n")
        try repo.commitAll("Third: \"quoted\" đường")
        try repo.git("tag", "v1")
        return (repo, try await GitClient.open(repo.root))
    }

    @Test func listsCommitsWithTheirNames() async throws {
        let (repo, git) = try await opened()
        defer { withExtendedLifetime(repo) {} }
        let all = try await git.history(.all)
        #expect(all.first?.subject == "Third: \"quoted\" đường" && all.last?.subject == "First" && all.count == 5)
        #expect(all[0].references == [.init(kind: .head, name: "HEAD"), .init(kind: .branch, name: "main"), .init(kind: .tag, name: "v1")]
            || all[0].references == [.init(kind: .head, name: "HEAD"), .init(kind: .tag, name: "v1"), .init(kind: .branch, name: "main")])
        #expect(all.first { $0.subject == "Merge side" }?.parents.count == 2 && all.last?.parents == [])
        #expect(try await git.history(.branch("refs/heads/side")).map(\.subject) == ["Side", "First"])
        #expect(try await git.history(.all, skip: 4).map(\.subject) == ["First"])
        #expect(try await git.history(.all, limit: 2).count == 2)
    }

    @Test func findsByMessageAndNumber() async throws {
        let (repo, git) = try await opened()
        defer { withExtendedLifetime(repo) {} }
        #expect(try await git.history(.all, containing: "SHOUTS").map(\.subject) == ["Second"])
        #expect(try await git.history(.all, containing: ".*").isEmpty)
        let id = try await git.history(.all)[1].id
        #expect(try await git.history(.all, containing: String(id.prefix(8))).map(\.id) == [id])
        #expect(try await git.history(.all, containing: "abcdef12").isEmpty)
    }

    @Test func findsTheCommitsOfAnAuthor() async throws {
        let (repo, git) = try await opened()
        defer { withExtendedLifetime(repo) {} }
        let me = try await git.history(.all)[0].author
        try repo.write("c.ts")
        try repo.git("add", "-A")
        try repo.git("commit", "-q", "--author=Old \(me) <a@example.com>", "-m", "One more (a+b)")
        try repo.git("commit", "-q", "--allow-empty", "--author=A. B* [x] <b@example.com>", "-m", "Odd")
        let authors = try await git.authors()
        #expect(Set(authors) == [me, "Old \(me)", "A. B* [x]"] && authors.first == "A. B* [x]")
        // The whole name, not the end of another one, and nothing in it is a pattern.
        #expect(try await git.history(.all, by: me).count == 5)
        #expect(try await git.history(.all, by: "A. B* [x]").map(\.subject) == ["Odd"])
        #expect(try await git.history(.all, by: "A.*").isEmpty)
        // A configured kind of pattern changes nothing.
        try repo.git("config", "grep.patternType", "perl")
        #expect(try await git.history(.all, containing: "(a+b)", by: "Old \(me)").map(\.subject) == ["One more (a+b)"])
        #expect(try await git.history(.branch("refs/heads/side"), by: me).map(\.subject) == ["Side", "First"])
        #expect(try await git.branches().first { $0.name == "main" }?.author == "A. B* [x]")
    }

    @Test func aRepositoryWithoutCommitsHasNoHistory() async throws {
        let repo = try TemporaryRepo()
        #expect(try await GitClient.open(repo.root).history(.all).isEmpty)
    }

    @Test func followsAFileOverItsRename() async throws {
        let (repo, git) = try await opened()
        defer { withExtendedLifetime(repo) {} }
        let commits = try await git.history(.file("b.ts"))
        #expect(commits.map(\.subject) == ["Third: \"quoted\" đường", "Second", "First"])
        #expect(commits.map { $0.file?.path } == ["b.ts", "b.ts", "a.ts"] && commits[1].file?.oldPath == "a.ts" && commits[2].file?.status == .added)
    }

    @Test func showsWhatACommitChanged() async throws {
        let (repo, git) = try await opened()
        defer { withExtendedLifetime(repo) {} }
        let commits = try await git.history(.all)
        func commit(_ subject: String) -> Commit { commits.first { $0.subject == subject }! }
        let second = try await git.files(of: commit("Second").revision)
        #expect(second.map(\.path) == ["b.ts"] && second[0].status == .renamed)
        // A merge shows what it brought to the branch, the first commit all of its files.
        #expect(try await git.files(of: commit("Merge side").revision).map(\.path) == ["side.ts"])
        let first = try await git.files(of: commit("First").revision)
        #expect(first.map(\.status) == [.added])
        guard case .diff(let diff) = try await git.load(second[0], since: "HEAD"), case .diff(let added) = try await git.load(first[0], since: "HEAD") else {
            Issue.record("No diff")
            return
        }
        #expect(diff.hunks == [Hunk(old: 1..<2, new: 1..<2)] && diff.new[1] == "TWO" && diff.new.count == 6)
        #expect(added.old.count == 0 && added.hunks == [Hunk(old: 0..<0, new: 0..<6)])
        #expect(try await git.message(of: commit("Second").id).text == "Second\n\nIt shouts.")
    }

    @Test func knowsWhoWroteALine() async throws {
        let (repo, git) = try await opened()
        try repo.write("b.ts", "zero\none\nTWO\nthree\nfour\nfive\nsix\nmine\n")
        guard case .commit(_, let author, _, let subject) = try await git.author(ofLine: 3, path: "b.ts") else { Issue.record("No author"); return }
        #expect(subject == "Second" && !author.isEmpty)
        #expect(try await git.author(ofLine: 8, path: "b.ts") == .uncommitted)
        let first = try await git.history(.all).last!.id
        guard case .commit(first, _, _, "First") = try await git.author(ofLine: 2, path: "a.ts", revision: first) else { Issue.record("Not the old version"); return }
        await #expect(throws: GitError.self) { try await git.author(ofLine: 99, path: "b.ts") }
    }

    @Test func theHistoryOfLinesThatMovedSince() async throws {
        let (repo, git) = try await opened()
        // Two new lines above, so line 5 on disk is line 3 of the commit.
        try repo.write("b.ts", "x\ny\nzero\none\nTWO\nthree\nfour\nfive\nsix\n")
        let file = ChangedFile(path: "b.ts", status: .modified)
        let scope = try #require(try await git.committedLines(5...5, of: file))
        guard case .lines(3...3, "b.ts", _) = scope else { Issue.record("\(scope)"); return }
        #expect(try await git.history(scope).map(\.subject) == ["Second", "First"])
        #expect(try await git.committedLines(1...2, of: file) == nil)
        #expect(try await git.committedLines(1...4, of: file).map { if case .lines(1...2, _, _) = $0 { true } else { false } } == true)
    }

    @Test func checksOutACommitAndStartsABranchThere() async throws {
        let (repo, git) = try await opened()
        let first = try await git.history(.all).last!.id
        try await git.checkOut(first, environment: environment)
        guard case .detached(let short) = try await git.head() else { Issue.record("On a branch"); return }
        #expect(first.hasPrefix(short) && FileManager.default.fileExists(atPath: repo.url("a.ts").path))
        try await git.createBranch("again", at: first, environment: environment)
        #expect(try await git.head() == .branch("again"))
        for name in ["-f", "a b", "main", ""] {
            await #expect(throws: GitError.self) { try await git.createBranch(name, at: first, environment: environment) }
        }
        // Work that would be lost stays, and git says so.
        try repo.write("a.ts", "mine\n")
        let main = try await git.history(.branch("refs/heads/main"))[0].id
        await #expect(throws: GitError.self) { try await git.checkOut(main, environment: environment) }
        #expect(try await git.head() == .branch("again"))
    }
}
