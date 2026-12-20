import AppKit

/// The folders opened lately, latest first; shared by the header, the welcome window and File › Open Recent.
final class RecentProjects {
    struct Entry: Equatable {
        let path: String
        /// nil for one taken over from the system's list, which has no times.
        let openedAt: Date?
        // Not through URL, which looks at the disk: a volume that does not answer would block the main thread.
        var name: String { (path as NSString).lastPathComponent }
        var shownPath: String { (path as NSString).abbreviatingWithTildeInPath }
    }

    static let limit = 50
    private static let key = "VibeDiff.recentProjects"
    private let storage: KeyValueStorage

    init(storage: KeyValueStorage = UserDefaults.standard) { self.storage = storage }

    var entries: [Entry] {
        ((storage.read(Self.key) as? [[String: Any]]) ?? []).compactMap { value in
            (value["path"] as? String).map { Entry(path: $0, openedAt: value["openedAt"] as? Date) }
        }
    }

    /// One folder has one entry, whichever way its path is written.
    static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    func note(_ url: URL, at date: Date = .now) {
        let path = Self.path(url)
        save([Entry(path: path, openedAt: date)] + entries.filter { $0.path != path })
    }

    /// Without having been opened; in front, as the end of the list is cut.
    func add(_ new: [Entry]) {
        let known = Set(entries.map(\.path))
        save(new.filter { !known.contains($0.path) } + entries)
    }

    func remove(_ path: String) { save(entries.filter { $0.path != path }) }
    func clear() { save([]) }

    /// Takes over the system's list the first time.
    func importOnce(_ urls: [URL]) {
        guard storage.read(Self.key) == nil else { return }
        var seen = Set<String>()
        save(urls.map(Self.path).filter { seen.insert($0).inserted }.map { Entry(path: $0, openedAt: nil) })
    }

    // MARK: Groups

    private static let groupsKey = "VibeDiff.projectGroups", closedKey = "VibeDiff.closedProjectGroups"

    /// By path. A group is there as long as a project is in it, also one that left the list.
    var groups: [String: String] { (storage.read(Self.groupsKey) as? [String: String]) ?? [:] }

    func setGroup(_ name: String?, of path: String) {
        var all = groups
        all[path] = name
        storage.write(all, Self.groupsKey)
    }

    /// nil takes the projects out of it.
    func renameGroup(_ name: String, to new: String?) {
        storage.write(groups.compactMapValues { $0 == name ? new : $0 }, Self.groupsKey)
    }

    var closedGroups: Set<String> {
        get { Set((storage.read(Self.closedKey) as? [String]) ?? []) }
        set { storage.write(newValue.sorted(), Self.closedKey) }
    }

    private func save(_ entries: [Entry]) {
        storage.write(entries.prefix(Self.limit).map { entry -> [String: Any] in
            var value: [String: Any] = ["path": entry.path]
            value["openedAt"] = entry.openedAt
            return value
        }, Self.key)
    }

    /// On a queue of its own: a volume that does not answer must hold neither the main thread nor the ones async work shares.
    nonisolated static func missing(_ paths: [String]) async -> Set<String> {
        await withCheckedContinuation { continuation in
            checks.async {
                continuation.resume(returning: Set(paths.filter { path in
                    var isFolder: ObjCBool = false
                    return !FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) || !isFolder.boolValue
                }))
            }
        }
    }

    private nonisolated static let checks = DispatchQueue(label: "VibeDiff.RecentProjects")
}
