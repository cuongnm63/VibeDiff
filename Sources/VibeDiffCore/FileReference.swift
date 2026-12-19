import Foundation

/// A file of the project as programs print it: `src/cart.ts:42:7`, `./cart.ts`, an absolute path or a file URL.
public struct FileReference: Equatable, Sendable {
    /// From the top of the repository.
    public let path: String
    public let line: Int?

    /// nil unless it is there and a file of the project. `folders`: where a relative path can start, the likeliest first.
    public init?(_ text: String, root: URL, folders: [URL]) {
        // The terminal takes the words after a path for a part of it.
        var text = text.hasPrefix("file:") ? URL(string: text)?.path(percentEncoded: false) ?? "" : text
        while !text.isEmpty {
            let (name, line) = FileQuery.splitPosition(text)
            for candidate in [(name, line), (text, nil)] {
                for folder in folders {
                    if let path = Self.path(of: candidate.0, in: folder, root: root) {
                        self.path = path
                        self.line = candidate.1
                        return
                    }
                }
            }
            guard let space = text.lastIndex(of: " ") else { return nil }
            text = String(text[..<space])
        }
        return nil
    }

    private static func path(of name: String, in folder: URL, root: URL) -> String? {
        guard !name.isEmpty else { return nil }
        let full = name.hasPrefix("~/") ? NSString(string: name).expandingTildeInPath : name
        let url = URL(fileURLWithPath: full, relativeTo: URL(fileURLWithPath: folder.path, isDirectory: true)).standardizedFileURL
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
        // Only folders are resolved: a link in the repository is a file of its own.
        func resolved(_ folder: URL) -> String { folder.resolvingSymlinksInPath().path + "/" }
        let file = resolved(url.deletingLastPathComponent()) + url.lastPathComponent, top = resolved(root)
        return file.hasPrefix(top) ? String(file.dropFirst(top.count)) : nil
    }
}
