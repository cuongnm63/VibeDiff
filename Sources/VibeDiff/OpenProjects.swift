import Foundation

/// The folders that have a window, for opening them again at the next launch; the last one had the keyboard last.
struct OpenProjects {
    private static let key = "VibeDiff.openProjects"
    let storage: KeyValueStorage

    var paths: [String] { (storage.read(Self.key) as? [String]) ?? [] }

    func opened(_ path: String) { storage.write(paths.filter { $0 != path } + [path], Self.key) }
    func closed(_ path: String) { storage.write(paths.filter { $0 != path }, Self.key) }
}
