import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) @MainActor struct PackageInstallTests {
    /// A workspace with its lock file at the top, a package with one of its own, and one where nothing was installed.
    private func makeRepo() throws -> TemporaryRepo {
        let repo = try TemporaryRepo()
        for path in ["package.json", "yarn.lock", "libs/ui/package.json", "site/package.json", "site/pnpm-lock.yaml", "tools/package.json", "tools/package-lock.json", "a.ts"] {
            try repo.write(path, "{}\n")
        }
        try repo.write(".gitignore", "node_modules\n")
        try repo.commitAll()
        for path in ["node_modules/x", "site/node_modules/x"] { try repo.write(path) }
        return repo
    }

    private func changes(_ paths: [String]) async throws -> [String] {
        let repo = try makeRepo(), client = try await GitClient.open(repo.root)
        let old = try #require(try await client.headCommit())
        for path in paths { try repo.write(path, "{\"a\": 1}\n") }
        try repo.commitAll()
        return try await client.installFolders(from: old, to: try #require(try await client.headCommit()))
    }

    @Test func installsWhereTheLockFileIs() async throws {
        #expect(try await changes(["libs/ui/package.json"]) == [""])
        #expect(try await changes(["package.json", "yarn.lock", "site/pnpm-lock.yaml"]) == ["", "site"])
        // Nothing was installed there, and that is no package.
        #expect(try await changes(["tools/package.json", "a.ts"]) == [])
    }

    @Test func findsTheManager() throws {
        let repo = try makeRepo()
        #expect(PackageManager.used(in: "", root: repo.root) == .yarn && PackageManager.used(in: "site", root: repo.root) == .pnpm)
    }

    @Test func aBranchThatIsLeftAtOnceInstallsNothing() async throws {
        let repo = try makeRepo()
        try repo.git("switch", "-q", "-c", "other")
        try repo.write("package.json", "{\"a\": 1}\n")
        try repo.commitAll()
        try repo.git("switch", "-q", "main")
        let model = ProjectModel(folder: repo.root)
        defer { model.stop() }
        var installs: [[String]] = []
        model.onInstall = { installs.append([$0] + $1) }
        model.settleTime = .seconds(1)
        model.start()
        #expect(await eventually { model.isWatching && model.hasReadPackages })
        try repo.git("switch", "-q", "other")
        #expect(await eventually { model.head == .branch("other") })
        try repo.git("switch", "-q", "main")
        #expect(await eventually { model.head == .branch("main") })
        try await Task.sleep(for: .seconds(1.5))
        #expect(installs.isEmpty)
        try repo.git("switch", "-q", "other")
        #expect(await eventually { installs == [["other", ""]] })
        // Not answered, so the packages are still those of the first branch.
        try repo.git("switch", "-q", "main")
        #expect(await eventually { installs.last == ["main"] })
        try repo.git("switch", "-q", "other")
        #expect(await eventually { installs.count == 3 })
        model.answeredInstall()
        // A commit on the branch installs nothing.
        try repo.write("package.json", "{\"a\": 2}\n")
        try repo.commitAll()
        try await Task.sleep(for: .seconds(1.5))
        #expect(installs.count == 3)
    }
}
