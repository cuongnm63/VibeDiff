import Foundation

/// The shell scripts of a project, which run like those of a `package.json`.
public enum ShellScript {
    static let extensions = ["sh", "bash", "zsh"]
    static let countLimit = 500

    public static func isOne(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }

    /// What starts it, as its first line says: also for a file that is not marked as executable. nil: it is not there.
    public static func command(of file: URL) -> [String]? {
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let first = String(decoding: (try? handle.read(upToCount: 512)) ?? Data(), as: UTF8.self).prefix { !$0.isNewline }
        let words = first.hasPrefix("#!") ? first.dropFirst(2).split(whereSeparator: \.isWhitespace).map(String.init) : []
        return (words.isEmpty ? [file.pathExtension.lowercased() == "zsh" ? "/bin/zsh" : "/bin/bash"] : words) + [file.path]
    }
}
