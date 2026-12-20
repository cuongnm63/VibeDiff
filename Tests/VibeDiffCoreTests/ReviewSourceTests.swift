import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

@Suite struct ReviewSourceTests {
    @Test(arguments: [
        ("git@github.com:shop/coffee.git", "github.com", "shop/coffee", true), ("https://token@gitlab.com/shop/web/milk/", "gitlab.com", "shop/web/milk", false),
        ("ssh://git@git.example.com:2222/shop/tea.js.git", "git.example.com", "shop/tea.js", true), ("work:shop/a", "work", "shop/a", true), ("HTTPS://x", "", "", false),
        ("/srv/github.com/a", "", "", false), ("../coffee", "", "", false), ("-oProxyCommand=x:a/b", "", "", false), ("file:///srv/a/b", "", "", false),
    ]) func addresses(text: String, host: String, path: String, isSSH: Bool) {
        let address = RemoteAddress(text)
        #expect(address?.host ?? "" == host && address?.path ?? "" == path && address?.isSSH ?? false == isSSH)
    }

    private func source(_ remotes: [(String, String)], glab: FakeGitHub? = nil) async throws -> ProjectSource? {
        let repo = try TemporaryRepo()
        for (name, address) in remotes { try repo.git("remote", "add", name, address) }
        return try await GitClient.open(repo.root).reviewSource(environment: ["PATH": (glab?.folder.url.path ?? "/var/empty") + ":/usr/bin:/bin", "HOME": "/var/empty"])
    }

    @Test func services() async throws {
        #expect(try await source([]) == nil)
        #expect(try await source([("origin", "git@github.com-work:shop/coffee.git")]) == ProjectSource(source: .gitHub, repositories: ["shop/coffee"]))
        #expect(try await source([("origin", "https://gitlab.com/shop/web/coffee.git")]) == ProjectSource(source: ReviewSource(service: .gitLab, host: "gitlab.com"), repositories: ["shop/web/coffee"]))
        #expect(try await source([("origin", "git@gitlab.example.com:shop/coffee.git")])?.source == ReviewSource(service: .gitLab, host: "gitlab.example.com"))
        // Bitbucket is asked only for the repositories of the project.
        #expect(try await source([("origin", "git@bitbucket.org:shop/coffee.git"), ("mai", "git@bitbucket.org:mai/coffee.git"), ("copy", "git@github.com:shop/coffee.git")])
            == ProjectSource(source: ReviewSource(service: .bitbucket, host: "bitbucket.org", repositories: ["shop/coffee", "mai/coffee"]), repositories: ["shop/coffee", "mai/coffee"]))
        // `origin` counts first, whatever the order.
        #expect(try await source([("a", "git@github.com:shop/coffee.git"), ("origin", "git@bitbucket.org:shop/coffee.git")])?.source.service == .bitbucket)
        #expect(try await source([("origin", "/srv/coffee.git"), ("web", "git@github.com:shop/coffee.git")])?.source == .gitHub)
    }

    @Test func aServerWithAnyName() async throws {
        let glab = try FakeGitHub("glab")
        try glab.answer("--host code.example.com", "linh\n")
        try glab.answer("config get user", "")
        #expect(try await source([("origin", "https://code.example.com/shop/coffee.git")], glab: glab)?.source == ReviewSource(service: .gitLab, host: "code.example.com"))
        #expect(try await source([("origin", "https://other.example.com/shop/coffee.git")], glab: glab) == nil)
        #expect(try await source([("origin", "https://code.example.com/shop/coffee.git")]) == nil)
    }

    @Test func pages() {
        func page(_ service: ReviewService, _ host: String) -> String? { ReviewSource(service: service, host: host).page(of: PullRequestID(repository: "shop/coffee", number: 12, service: service))?.absoluteString }
        #expect(page(.gitHub, "github.com") == "https://github.com/shop/coffee/pull/12")
        #expect(page(.gitLab, "code.example.com") == "https://code.example.com/shop/coffee/-/merge_requests/12")
        #expect(page(.bitbucket, "bitbucket.org") == "https://bitbucket.org/shop/coffee/pull-requests/12")
    }

    @Test func linesInBothVersions() {
        func lines(_ text: String) -> TextLines { TextLines(text) }
        let diff = FileDiff(old: lines("a\nb\nc\nd\ne\n"), new: lines("a\nB\nBB\nc\nd\n"), hunks: [Hunk(old: 1..<2, new: 1..<3), Hunk(old: 4..<5, new: 5..<5)])
        #expect(diff.codeLine(0, isOld: false) == CodeLine(kind: .unchanged, old: 1, new: 1))
        #expect(diff.codeLine(2, isOld: false) == CodeLine(kind: .added, old: 3, new: 3))
        #expect(diff.codeLine(1, isOld: true) == CodeLine(kind: .removed, old: 2, new: 2))
        #expect(diff.codeLine(3, isOld: false) == CodeLine(kind: .unchanged, old: 3, new: 4))
        #expect(diff.codeLine(2, isOld: true) == CodeLine(kind: .unchanged, old: 3, new: 4))
        #expect(diff.codeLine(4, isOld: true) == CodeLine(kind: .removed, old: 5, new: 6))
    }
}

@Suite struct KeychainTokenTests {
    /// In a keychain of its own, never the user's.
    @Test func aTokenIsKept() async throws {
        let folder = try TemporaryFolder(), file = folder.url.appendingPathComponent("test.keychain-db").path
        let process = try Process.run(URL(fileURLWithPath: "/usr/bin/security"), arguments: ["create-keychain", "-p", "test", file])
        process.waitUntilExit()
        let store = KeychainToken(name: "VibeDiff test", keychain: file)
        #expect(await store.read() == nil)
        // Longer than what `security` takes when it asks for a password itself.
        let token = "ATATT" + String(repeating: "aB3_-=", count: 60)
        try await store.write(token)
        #expect(await store.read() == token)
        try await store.write("another-token")
        #expect(await KeychainToken(name: "VibeDiff test", keychain: file).read() == "another-token")
        await #expect(throws: ReviewProblem.self) { try await store.write("with \"quotes\" in it") }
        #expect(await KeychainToken(name: "VibeDiff other", keychain: file).read() == nil)
    }
}
