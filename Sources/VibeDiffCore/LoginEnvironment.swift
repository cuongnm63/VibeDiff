import Foundation
import os

/// The environment of the user's login shell, as their terminal would have it.
public enum LoginEnvironment {
    public static let marker = "\0VIBEDIFF-ENV\0"
    /// Printed after the variables, so reading can stop before a process the startup files left behind closes the output.
    public static let endMarker = "\0VIBEDIFF-END\0"

    public static func arguments() -> [String] {
        ["-l", "-i", "-c", "/usr/bin/printf '\\0VIBEDIFF-ENV\\0'; /usr/bin/env -0; /usr/bin/printf '\\0VIBEDIFF-END\\0'"]
    }

    /// What a new Terminal window starts its shell with; the user's startup files decide the rest.
    static func base(from app: [String: String]) -> [String: String] {
        let kept = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "__CF_USER_TEXT_ENCODING", "SSH_AUTH_SOCK"]
        var base = app.filter { kept.contains($0.key) }
        base["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return base
    }

    /// The variables between the markers; text the shell's startup files print before them is skipped.
    public static func parse(_ output: Data) -> [String: String]? {
        guard let start = output.firstRange(of: Data(marker.utf8)) else { return nil }
        var block = output[start.upperBound...]
        // Unambiguous: every env -0 entry holds a "=", so none is "VIBEDIFF-END".
        if let end = block.firstRange(of: Data(endMarker.utf8)) { block = block[..<end.lowerBound] }
        var environment: [String: String] = [:]
        // Only entries ended by NUL: anything after the last one was printed by the shell on exit.
        for entry in block.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
            guard let equals = entry.firstIndex(of: UInt8(ascii: "=")), equals != entry.startIndex else { continue }
            environment[String(decoding: entry[..<equals], as: UTF8.self)] = String(decoding: entry[(equals + 1)...], as: UTF8.self)
        }
        return environment
    }

    /// Runs `shell` as a login shell from a minimal part of `fallback`, the app's own environment, with stdin from /dev/null.
    /// When it fails or takes longer than `timeout`, returns `fallback` without Claude Code's nesting variables.
    public static func load(shell: String, fallback: [String: String], timeout: Duration = .seconds(5)) async -> [String: String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = arguments()
        process.environment = base(from: fallback)
        let start = Data(marker.utf8), end = Data(endMarker.utf8)
        let output: Data? = await withCheckedContinuation { continuation in
            let once = OSAllocatedUnfairLock<CheckedContinuation<Data?, Never>?>(initialState: continuation)
            let finish: @Sendable (Data?) -> Bool = { data in
                guard let continuation = once.withLock({ $0.take() }) else { return false }
                continuation.resume(returning: data)
                return true
            }
            let run = Task.detached {
                let result = try? await ProcessStream.run(process, into: Data()) { output, piece in
                    output.append(piece)
                    guard let marker = output.firstRange(of: start) else { return true }
                    return output[marker.upperBound...].firstRange(of: end) == nil
                }
                _ = finish(result?.state)
            }
            Task.detached {
                try? await Task.sleep(for: timeout)
                guard finish(nil) else { return }
                run.cancel()
                // An interactive shell ignores the SIGTERM that cancelling sends; Process gives the shell its own group.
                let pid = process.processIdentifier
                if pid > 0 { killpg(pid, SIGKILL) }
            }
        }
        return output.flatMap(parse) ?? ShellEnvironment.withoutNesting(fallback)
    }

    /// The first regular executable file called `name` in the absolute folders of `path`.
    public static func executable(named name: String, path: String?) -> URL? {
        for folder in (path ?? "").split(separator: ":") where folder.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent(name)
            if isExecutableFile(candidate.path) { return candidate }
        }
        return nil
    }

    static func isExecutableFile(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}

/// One per run of the app; loaded again after `forget`.
@MainActor public enum LoginEnvironmentCache {
    private static var loading: Task<[String: String], Never>?

    public static func environment() async -> [String: String] {
        if let loading { return await loading.value }
        let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
        let task = Task { await LoginEnvironment.load(shell: shell, fallback: ProcessInfo.processInfo.environment) }
        loading = task
        return await task.value
    }

    public static func forget() {
        loading = nil
    }
}
