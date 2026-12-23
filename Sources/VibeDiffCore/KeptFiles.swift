import Foundation

/// The last few files that were on screen, to have them back at once.
struct KeptFiles {
    static let limit = 12
    static let byteLimit = 6_000_000
    private var files: [(file: ChangedFile, diff: FileDiff)] = []

    mutating func keep(_ file: ChangedFile, _ loaded: LoadedFile?) {
        forget(file.id)
        guard case .diff(let diff)? = loaded else { return }
        files.append((file, diff))
        while files.count > Self.limit || files.reduce(0, { $0 + $1.diff.old.text.utf8.count + $1.diff.new.text.utf8.count }) > Self.byteLimit { files.removeFirst() }
    }

    mutating func forget(_ id: String) { files.removeAll { $0.file.id == id } }
    mutating func removeAll() { files = [] }

    /// Only with the text that is on disk now: what it is compared with is asked for again anyway.
    func loaded(_ file: ChangedFile, in root: URL?) -> LoadedFile? {
        guard let kept = files.first(where: { $0.file == file })?.diff else { return nil }
        if file.revision == nil {
            guard let root, file.status != .deleted, case .text(let now)? = try? FileContent.load(root.appendingPathComponent(file.path)), now == kept.new else { return nil }
        }
        return .diff(kept)
    }
}
