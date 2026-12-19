import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) struct PackageScriptsTests {
    private func packages(_ repo: TemporaryRepo, untracked: [String] = []) async throws -> [ScriptPackage] {
        try await GitClient.open(repo.root).scriptPackages(untracked: untracked)
    }

    @Test func keepsTheOrderOfTheFile() async throws {
        let repo = try TemporaryRepo()
        try repo.write("package.json", #"{"name": "shop", "build": "not this", "scripts" : {"dev": "vite", "build": "say \"test\": ok", "test": "vitest", "a.b:c": "x", "--bad": "x", "n": 3}}"#)
        try repo.commitAll()
        let found = try await packages(repo)
        #expect(found.count == 1 && found[0].name == "shop" && found[0].folder == "" && found[0].manager == .npm)
        #expect(found[0].scripts.map(\.name) == ["dev", "build", "test", "a.b:c"])
        #expect(found[0].scripts[1].command == #"say "test": ok"#)
    }

    @Test func findsPackagesInsideAndTheirManager() async throws {
        let repo = try TemporaryRepo()
        let scripts = #""scripts": {"dev": "x"}}"#
        try repo.write("package.json", #"{"packageManager": "pnpm@9.1.0", "# + scripts)
        try repo.write("yarn.lock", "")
        try repo.write("apps/web/package.json", "{" + scripts)
        try repo.write("tools/package.json", "{" + scripts)
        try repo.write("tools/package-lock.json", "{}")
        try repo.commitAll()
        try repo.write("new/package.json", "{" + scripts)
        let found = try await packages(repo, untracked: ["new/package.json"])
        #expect(found.map(\.folder) == ["", "apps/web", "new", "tools"])
        #expect(found.map(\.manager) == [.pnpm, .pnpm, .pnpm, .npm])
        #expect(found.map(\.name) == [repo.root.lastPathComponent, "web", "new", "tools"])
    }

    @Test func leavesOutWhatHasNoUsableScripts() async throws {
        let repo = try TemporaryRepo()
        try repo.write("broken/package.json", #"{"scripts": {"#)
        try repo.write("array/package.json", #"["scripts"]"#)
        try repo.write("none/package.json", #"{"name": "x"}"#)
        try repo.write("wrong/package.json", #"{"scripts": ["dev"]}"#)
        try repo.write("huge/package.json", #"{"scripts": {"dev": "x"}, "pad": ""# + String(repeating: "x", count: 1_000_001) + #""}"#)
        try repo.write("gone/package.json", #"{"scripts": {"dev": "x"}}"#)
        try repo.commitAll()
        try repo.remove("gone/package.json")
        #expect(try await packages(repo) == [])
    }

    @Test @MainActor func theModelFollowsScriptsAndFiles() async throws {
        let repo = try TemporaryRepo()
        try repo.write("package.json", #"{"scripts": {"dev": "x"}}"#)
        try repo.commitAll()
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { try await $0.load($1, since: $2) }
        defer { model.stop() }
        model.start()
        #expect(await eventually { model.packages.first?.scripts.map(\.name) == ["dev"] })
        #expect(model.fileTree == nil)
        model.showsAllFiles = true
        #expect(await eventually { model.fileTree?.count == 1 })
        try repo.write("package.json", #"{"scripts": {"dev": "x", "test": "y"}}"#)
        #expect(await eventually { model.packages.first?.scripts.map(\.name) == ["dev", "test"] })
        try repo.git("checkout", "-q", "--", ".")

        // New commits with more files, as after a pull: the list of changes is empty before and after.
        #expect(await eventually { model.files.isEmpty && model.packages.first?.scripts.count == 1 })
        try repo.git("switch", "-q", "-c", "later")
        try repo.write("more.ts")
        try repo.commitAll()
        try repo.git("branch", "-f", "target")
        try repo.git("reset", "-q", "--hard", "HEAD~1")
        #expect(await eventually { model.fileTree?.count == 1 && model.head == .branch("later") })
        try repo.git("merge", "-q", "--ff-only", "target")
        #expect(await eventually { model.fileTree?.count == 2 })
        model.showsAllFiles = false
        #expect(model.fileTree == nil)
    }
}
