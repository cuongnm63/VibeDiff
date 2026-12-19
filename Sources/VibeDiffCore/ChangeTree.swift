import Foundation

/// Changed files in the folders of the project, every folder on its own as in `FileTree`; folders first, each kind by name without regard to case.
public struct ChangeFolder: Equatable, Sendable {
    /// "" for the top.
    public let path: String
    public let name: String
    /// Files in this folder and the ones below it.
    public let count: Int
    public let folders: [ChangeFolder]
    public let files: [ChangedFile]

    public static let empty = ChangeFolder(path: "", name: "", count: 0, folders: [], files: [])

    /// In the order a fully open tree shows them.
    public var allFiles: [ChangedFile] { folders.flatMap(\.allFiles) + files }

    public static func tree(of files: [ChangedFile]) -> ChangeFolder {
        let root = Node()
        for file in files {
            var node = root
            let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
            for part in parts.dropLast() {
                let name = String(part)
                if let next = node.folders[name] { node = next } else {
                    let next = Node()
                    node.folders[name] = next
                    node = next
                }
            }
            node.files.append((String(parts.last ?? ""), file))
        }
        return folder(root, path: "", name: "")
    }

    private final class Node {
        var folders: [String: Node] = [:]
        var files: [(name: String, file: ChangedFile)] = []
    }

    private static func folder(_ node: Node, path: String, name: String) -> ChangeFolder {
        let folders = node.folders.keys.sorted(by: PathOrder.names).map { key in
            folder(node.folders[key]!, path: path.isEmpty ? key : path + "/" + key, name: key)
        }
        let files = node.files.sorted { PathOrder.names($0.name, $1.name) }.map(\.file)
        return ChangeFolder(path: path, name: name, count: files.count + folders.reduce(0) { $0 + $1.count }, folders: folders, files: files)
    }
}
