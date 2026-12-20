import Foundation

/// `feature/cart` is `cart` in the folder `feature`. Folders come first, and each kind is from A to Z.
public struct BranchFolder: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Without the folders.
        public let name: String
        public let branch: Branch
    }

    public let name: String
    /// With a slash at its end; "" for the top.
    public let path: String
    public let folders: [BranchFolder]
    public let entries: [Entry]
    /// Also in the folders below.
    public let count: Int

    public init(of branches: [Branch]) { self.init(name: "", path: "", branches) }

    private init(name: String, path: String, _ branches: [Branch]) {
        (self.name, self.path, count) = (name, path, branches.count)
        var inner: [String: [Branch]] = [:], own: [Entry] = []
        for branch in branches {
            let rest = branch.name.dropFirst(path.count)
            if let slash = rest.firstIndex(of: "/") { inner[String(rest[..<slash]), default: []].append(branch) } else { own.append(Entry(name: String(rest), branch: branch)) }
        }
        folders = inner.keys.sorted(by: Self.isBefore).map { BranchFolder(name: $0, path: path + $0 + "/", inner[$0]!) }
        entries = own.sorted { Self.isBefore($0.name, $1.name) }
    }

    public static func isBefore(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

    public func contains(where matches: (Branch) -> Bool) -> Bool { entries.contains { matches($0.branch) } || folders.contains { $0.contains(where: matches) } }
}
