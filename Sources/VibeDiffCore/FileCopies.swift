import Foundation

public enum FileCopies {
    public struct IntoItself: LocalizedError {
        let name: String
        public var errorDescription: String? { "\u{201C}\(name)\u{201D} cannot be put into itself." }
    }

    /// Never over something: what has the name of another gets one of its own, as in Finder. Returns the copies.
    public static func copy(_ sources: [URL], into folder: URL) throws -> [URL] {
        try check(sources, folder)
        return try sources.map { source in
            let copy = folder.appendingPathComponent(freeName(for: source, in: folder))
            try FileManager.default.copyItem(at: source, to: copy)
            return copy
        }
    }

    /// The same for moving; what is in the folder already stays as it is.
    public static func move(_ sources: [URL], into folder: URL) throws -> [URL] {
        try check(sources, folder)
        return try sources.map { source in
            if source.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path { return source }
            let place = folder.appendingPathComponent(freeName(for: source, in: folder))
            try FileManager.default.moveItem(at: source, to: place)
            return place
        }
    }

    private static func check(_ sources: [URL], _ folder: URL) throws {
        let target = folder.resolvingSymlinksInPath().path + "/"
        // A link is copied as a link, wherever it leads.
        for source in sources where target.hasPrefix(source.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(source.lastPathComponent).path + "/") { throw IntoItself(name: source.lastPathComponent) }
    }

    static func freeName(for source: URL, in folder: URL) -> String {
        let name = source.lastPathComponent, isTaken = { (name: String) in
            // Without following a link, which may lead nowhere.
            (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)) != nil
        }
        guard isTaken(name) else { return name }
        let isFolder = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        let end = isFolder ? "" : (name as NSString).pathExtension, start = end.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 1
        while true {
            let next = start + (number == 1 ? " copy" : " copy \(number)") + (end.isEmpty ? "" : "." + end)
            if !isTaken(next) { return next }
            number += 1
        }
    }
}
