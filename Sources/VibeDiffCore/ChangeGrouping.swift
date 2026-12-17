import Foundation

public struct ChangeGroup: Equatable, Sendable {
    public let title: String
    public let files: [ChangedFile]
}

public enum ChangeGrouping {
    /// Groups files by folder. Root-level files come first under `rootName`; the order is case-insensitive.
    public static func group(_ files: [ChangedFile], rootName: String) -> [ChangeGroup] {
        var byFolder: [String: [ChangedFile]] = [:]
        for file in files { byFolder[folder(of: file.path), default: []].append(file) }
        let folders = byFolder.keys.sorted { lhs, rhs in
            if lhs.isEmpty != rhs.isEmpty { return lhs.isEmpty }
            return inOrder(lhs, rhs)
        }
        return folders.map { folder in
            let sorted = byFolder[folder]!.sorted { inOrder($0.path, $1.path) }
            return ChangeGroup(title: folder.isEmpty ? rootName : folder, files: sorted)
        }
    }

    private static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private static func inOrder(_ lhs: String, _ rhs: String) -> Bool {
        switch lhs.compare(rhs, options: [.caseInsensitive, .literal]) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: lhs < rhs
        }
    }
}
