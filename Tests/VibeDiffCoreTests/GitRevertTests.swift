import Foundation
import Testing
@testable import VibeDiffCore

@Suite struct GitRevertTests {
    private let environment = ["PATH": "/usr/bin:/bin"]

    /// Takes the place of the Trash.
    private final class Bin: @unchecked Sendable {
        let url: URL
        init(_ repo: TemporaryRepo) { url = repo.container.appendingPathComponent("bin") }
        func take(_ folder: URL) throws { try FileManager.default.moveItem(at: folder, to: url) }
        func text(_ path: String) -> String? { try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }
    }

    private func text(_ path: String, _ repo: TemporaryRepo) -> String? { try? String(contentsOf: repo.url(path), encoding: .utf8) }

    @Test func everyKindOfChangeGoesBack() async throws {
        let repo = try TemporaryRepo()
        for path in ["edited.txt", "staged.txt", "gone.txt", "old name.txt", "kept.txt"] { try repo.write(path, "first \(path)\n") }
        try repo.commitAll()
        try repo.write("edited.txt", "second\n")
        try repo.write("staged.txt", "second\n")
        try repo.git("add", "staged.txt")
        try repo.remove("gone.txt")
        try repo.git("mv", "old name.txt", "new name.txt")
        try repo.write("added.txt", "added\n")
        try repo.git("add", "added.txt")
        try repo.write("folder/[new].txt", "new\n")
        try repo.write("kept.txt", "mine\n")
        let git = try await GitClient.open(repo.root), bin = Bin(repo)
        let uncommitted = try await git.uncommittedFiles()
        #expect(uncommitted.files.count == 7)
        try await git.revert(uncommitted.files.filter { $0.path != "kept.txt" }, to: uncommitted.commit, environment: environment, discard: bin.take)
        #expect(try await git.uncommittedFiles().files.map(\.path) == ["kept.txt"])
        for path in ["edited.txt", "staged.txt", "gone.txt", "old name.txt"] { #expect(text(path, repo) == "first \(path)\n") }
        for path in ["new name.txt", "added.txt", "folder/[new].txt"] { #expect(text(path, repo) == nil) }
        #expect(text("kept.txt", repo) == "mine\n")
        // What was there can be found again.
        #expect(bin.text("edited.txt") == "second\n" && bin.text("staged.txt") == "second\n" && bin.text("added.txt") == "added\n" && bin.text("folder/[new].txt") == "new\n")
        #expect(bin.text("new name.txt") == "first old name.txt\n" && bin.text("kept.txt") == nil)
    }

    @Test func nothingChangesWhenItCannotBeKept() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.commitAll()
        try repo.write("a.txt", "two\n")
        try repo.write("new.txt", "new\n")
        let git = try await GitClient.open(repo.root), uncommitted = try await git.uncommittedFiles()
        struct Full: Error {}
        await #expect(throws: Full.self) { try await git.revert(uncommitted.files, to: uncommitted.commit, environment: environment) { _ in throw Full() } }
        #expect(text("a.txt", repo) == "two\n" && text("new.txt", repo) == "new\n")
        // Nor when the commit is another one than the user saw.
        try repo.git("commit", "-q", "--allow-empty", "-m", "other")
        await #expect(throws: GitError.self) { try await git.revert(uncommitted.files, to: uncommitted.commit, environment: environment) { _ in } }
        #expect(text("a.txt", repo) == "two\n" && text("new.txt", repo) == "new\n")
    }

    @Test func beforeTheFirstCommitNewFilesGo() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.git("add", "a.txt")
        let git = try await GitClient.open(repo.root), bin = Bin(repo), uncommitted = try await git.uncommittedFiles()
        try await git.revert(uncommitted.files, to: uncommitted.commit, environment: environment, discard: bin.take)
        #expect(text("a.txt", repo) == nil && bin.text("a.txt") == "one\n")
    }

    @Test func addsFiles() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.txt", "one\n")
        try repo.commitAll()
        try repo.write("a.txt", "two\n")
        try repo.write("new.txt")
        try repo.write("other.txt")
        let git = try await GitClient.open(repo.root)
        try await git.add(try await git.uncommittedFiles().files.filter { $0.path != "other.txt" }, environment: environment)
        #expect(try repo.git("status", "--porcelain") == "M  a.txt\nA  new.txt\n?? other.txt\n")
    }
}
