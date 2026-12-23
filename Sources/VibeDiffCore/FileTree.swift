import Foundation

/// All files of a repository as sorted paths in one block of memory; folders are found by binary search when they are opened.
public struct FileTree: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let isFolder: Bool
    }

    private let bytes: [UInt8]
    /// Where each path starts and ends, in byte order of the paths.
    private let ranges: [Range<UInt32>]
    public var count: Int { ranges.count }

    /// `output`: paths ended by NUL, in any order. `deleted` are left out.
    public init(_ output: Data, without deleted: [String] = []) {
        bytes = [UInt8](output)
        var found: [Range<UInt32>] = []
        var start = 0
        bytes.withUnsafeBufferPointer { bytes in
            for index in bytes.indices where bytes[index] == 0 {
                // A name ending in a slash is another repository inside this one.
                if index > start, bytes[index - 1] != 0x2F { found.append(UInt32(start)..<UInt32(index)) }
                start = index + 1
            }
            found.sort { Self.compare(bytes, $0, $1) < 0 }
            let gone = Set(deleted.compactMap { path -> Int? in
                let key = Array(path.utf8)
                let index = Self.first(bytes, found, notBelow: key)
                guard index < found.count, bytes[Int(found[index].lowerBound)..<Int(found[index].upperBound)].elementsEqual(key) else { return nil }
                return index
            })
            if !gone.isEmpty { found = found.indices.filter { !gone.contains($0) }.map { found[$0] } }
        }
        ranges = found
    }

    private static func compare(_ bytes: UnsafeBufferPointer<UInt8>, _ a: Range<UInt32>, _ b: Range<UInt32>) -> Int {
        let order = memcmp(bytes.baseAddress! + Int(a.lowerBound), bytes.baseAddress! + Int(b.lowerBound), min(a.count, b.count))
        return order != 0 ? Int(order) : a.count - b.count
    }

    func withPath<T>(_ index: Int, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
        bytes.withUnsafeBufferPointer { body(UnsafeBufferPointer(rebasing: $0[Int(ranges[index].lowerBound)..<Int(ranges[index].upperBound)])) }
    }

    public func contains(_ path: String) -> Bool {
        let key = Array(path.utf8)
        return bytes.withUnsafeBufferPointer { bytes in
            let index = Self.first(bytes, ranges, notBelow: key)
            return index < ranges.count && bytes[Int(ranges[index].lowerBound)..<Int(ranges[index].upperBound)].elementsEqual(key)
        }
    }

    /// `path` itself if it is a file, else all files below it.
    public func files(at path: String) -> [String] {
        if contains(path) { return [path] }
        return entries(in: path).flatMap { entry in entry.isFolder ? files(at: path + "/" + entry.name) : [path + "/" + entry.name] }
    }

    /// What is directly in `folder` ("" for the top), folders first, each kind by name without regard to case.
    public func entries(in folder: String) -> [Entry] {
        let prefix = folder.isEmpty ? [] : Array(folder.utf8) + [0x2F]
        var folders: [String] = [], files: [String] = []
        bytes.withUnsafeBufferPointer { bytes in
            var index = Self.first(bytes, ranges, notBelow: prefix)
            while index < ranges.count {
                let path = UnsafeBufferPointer(rebasing: bytes[Int(ranges[index].lowerBound)..<Int(ranges[index].upperBound)])
                guard path.count > prefix.count, path.starts(with: prefix) else { break }
                let rest = path[prefix.count...]
                if let slash = rest.firstIndex(of: 0x2F) {
                    folders.append(String(decoding: rest[..<slash], as: UTF8.self))
                    // Past everything in that folder: "0" follows "/".
                    index = Self.first(bytes, ranges, notBelow: Array(path[..<slash]) + [0x30], from: index)
                } else {
                    files.append(String(decoding: rest, as: UTF8.self))
                    index += 1
                }
            }
        }
        return folders.sorted(by: PathOrder.names).map { Entry(name: $0, isFolder: true) }
            + files.sorted(by: PathOrder.names).map { Entry(name: $0, isFolder: false) }
    }

    private static func first(_ bytes: UnsafeBufferPointer<UInt8>, _ ranges: [Range<UInt32>], notBelow key: [UInt8], from start: Int = 0) -> Int {
        var low = start, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            let path = bytes[Int(ranges[middle].lowerBound)..<Int(ranges[middle].upperBound)]
            if path.lexicographicallyPrecedes(key) { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

enum PathOrder {
    static func names(_ lhs: String, _ rhs: String) -> Bool {
        switch lhs.compare(rhs, options: [.caseInsensitive, .literal]) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: lhs < rhs
        }
    }
}

extension GitClient {
    /// Tracked and new files, without ignored ones; also those of the submodules that are here.
    public func fileTree() async throws -> FileTree {
        let (all, missing) = try await listedPaths()
        return FileTree(all, without: missing)
    }

    private func listedPaths() async throws -> (all: Data, missing: [String]) {
        async let all = run(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--deduplicate"])
        // Those are in the list above as well.
        async let deleted = run(["ls-files", "-z", "--deleted", "--deduplicate"])
        var found = (all: try await all, missing: Self.splitFields(try await deleted))
        guard hasSubmodules else { return found }
        for (path, _) in try await recordedSubmodules() {
            guard let inner = try? await repository(path).listedPaths() else { continue }
            // Git lists the submodule itself like a file.
            found.missing += [path] + inner.missing.map { path + "/" + $0 }
            let prefix = Data((path + "/").utf8)
            for name in inner.all.split(separator: 0) { found.all += prefix + name + [0] }
        }
        return found
    }
}
