import Foundation
import Testing
@testable import VibeDiffCore

struct LoginEnvironmentTests {
    @Test func parsesAfterTheMarker() {
        let output = Data(("motd\n" + LoginEnvironment.marker + "PATH=/a\0HOME=/h\0A=x=y\nz\0").utf8)
        #expect(LoginEnvironment.parse(output) == ["PATH": "/a", "HOME": "/h", "A": "x=y\nz"])
    }

    @Test func noMarkerIsNil() {
        #expect(LoginEnvironment.parse(Data("PATH=/a\0HOME=/h\0".utf8)) == nil)
    }

    @Test func argumentsAreExact() {
        #expect(LoginEnvironment.arguments() == ["-l", "-i", "-c", "/usr/bin/printf '\\0VIBEDIFF-ENV\\0'; /usr/bin/env -0"])
    }

    @Test func loadsFromALoginShell() async {
        let environment = await LoginEnvironment.load(shell: "/bin/sh", fallback: [:])
        #expect(environment["PATH"]?.contains("/usr/bin") == true)
    }

    @Test func fallsBackAfterTheTimeout() async throws {
        let folder = try TemporaryFolder()
        let shell = folder.url.appendingPathComponent("slow-shell")
        try "#!/bin/sh\nsleep 10\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let started = ContinuousClock.now
        let environment = await LoginEnvironment.load(shell: shell.path, fallback: ["PATH": "/fallback"], timeout: .milliseconds(500))
        #expect(environment == ["PATH": "/fallback"])
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func findsTheFirstExecutable() throws {
        let folder = try TemporaryFolder()
        let a = folder.url.appendingPathComponent("a"), b = folder.url.appendingPathComponent("b"), c = folder.url.appendingPathComponent("c")
        for directory in [a, b, c] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try "plain".write(to: a.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: b.appendingPathComponent("claude"), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: c.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: c.appendingPathComponent("claude").path)

        let found = LoginEnvironment.executable(named: "claude", path: [a.path, b.path, c.path].joined(separator: ":"))
        #expect(found?.path == c.appendingPathComponent("claude").path)
        #expect(LoginEnvironment.executable(named: "claude", path: a.path) == nil)
        #expect(LoginEnvironment.executable(named: "claude", path: nil) == nil)
    }
}

/// An empty folder with symlinks resolved, removed when the value is released.
final class TemporaryFolder: @unchecked Sendable {
    let url: URL

    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vibediff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = URL(fileURLWithPath: String(cString: realpath(base.path, nil)), isDirectory: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
