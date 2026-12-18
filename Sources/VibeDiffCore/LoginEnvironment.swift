import Foundation
import os

/// The environment of the user's login shell, as their terminal would have it.
public enum LoginEnvironment {
    public static let marker = "\0VIBEDIFF-ENV\0"

    public static func arguments() -> [String] {
        ["-l", "-i", "-c", "/usr/bin/printf '\\0VIBEDIFF-ENV\\0'; /usr/bin/env -0"]
    }

    /// The variables after the marker; text the shell's startup files print before it is skipped.
    public static func parse(_ output: Data) -> [String: String]? {
        guard let start = output.firstRange(of: Data(marker.utf8)) else { return nil }
        var environment: [String: String] = [:]
        // Only entries ended by NUL: anything after the last one was printed by the shell on exit.
        for entry in output[start.upperBound...].split(separator: 0, omittingEmptySubsequences: false).dropLast() {
            guard let equals = entry.firstIndex(of: UInt8(ascii: "=")), equals != entry.startIndex else { continue }
            environment[String(decoding: entry[..<equals], as: UTF8.self)] = String(decoding: entry[(equals + 1)...], as: UTF8.self)
        }
        return environment
    }

    /// Runs `shell` with stdin from /dev/null; returns `fallback` when it fails or takes longer than `timeout`.
    public static func load(shell: String, fallback: [String: String], timeout: Duration = .seconds(5)) async -> [String: String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = arguments()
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
                    return true
                }
                _ = finish(result?.state)
            }
            Task.detached {
                try? await Task.sleep(for: timeout)
                guard finish(nil) else { return }
                run.cancel()
                // An interactive shell ignores the SIGTERM that cancelling sends.
                let pid = process.processIdentifier
                if pid > 0 { kill(pid, SIGKILL) }
            }
        }
        return output.flatMap(parse) ?? fallback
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
