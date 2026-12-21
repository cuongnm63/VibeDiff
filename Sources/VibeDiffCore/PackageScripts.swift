import Foundation

public enum PackageManager: String, Sendable, CaseIterable {
    case npm, yarn, pnpm, bun

    static let lockFiles: [(name: String, manager: PackageManager)] = [
        ("pnpm-lock.yaml", .pnpm), ("yarn.lock", .yarn), ("bun.lock", .bun), ("bun.lockb", .bun),
        ("package-lock.json", .npm), ("npm-shrinkwrap.json", .npm),
    ]
}

/// One script of one package, or a shell script; what the history keeps.
public struct ScriptID: Hashable, Sendable {
    /// Relative to the repository, "" for the top.
    public let folder: String
    public let name: String
    /// `name` is the path of a shell script.
    public let isFile: Bool
    /// The package manager's own install, no script.
    public let isInstall: Bool

    public init(folder: String, name: String) { (self.folder, self.name, isFile, isInstall) = (folder, name, false, false) }
    public init(file: String) { (folder, name, isFile, isInstall) = ("", file, true, false) }
    public init(installIn folder: String) { (self.folder, name, isFile, isInstall) = (folder, "install", false, true) }
}

/// A `package.json` that has scripts.
public struct ScriptPackage: Equatable, Sendable {
    public struct Script: Equatable, Sendable {
        public let name: String
        public let command: String
    }

    public let folder: String
    /// From the file, else the folder's name.
    public let name: String
    public let manager: PackageManager
    /// In the order of the file.
    public let scripts: [Script]

    static let countLimit = 500
}

/// Reads `package.json` files and remembers them until they change; used from one refresh at a time.
final class PackageReader: @unchecked Sendable {
    static let sizeLimit = 1_000_000
    static let scriptLimit = 500

    private struct Contents {
        var name: String?
        var manager: PackageManager?
        var scripts: [ScriptPackage.Script] = []
    }
    private struct Stamp: Equatable {
        let inode: ino_t, size: off_t, seconds: Int, nanoseconds: Int
    }
    private var known: [String: (stamp: Stamp, contents: Contents?)] = [:]
    /// By folder, for one reading.
    private var managers: [String: PackageManager?] = [:]
    /// How many files were parsed; for tests.
    private(set) var parsed = 0

    /// `paths` are `package.json` files relative to `root`; broken ones and ones without scripts are left out.
    func read(_ paths: [String], in root: URL) -> [ScriptPackage] {
        managers = [:]
        // By folder, the top first.
        let folders = paths.map(Self.parent).sorted(by: PathOrder.names).prefix(ScriptPackage.countLimit)
        let packages = folders.compactMap { folder -> ScriptPackage? in
            guard let contents = contents(folder, root), !contents.scripts.isEmpty else { return nil }
            return ScriptPackage(folder: folder, name: contents.name ?? (folder.isEmpty ? root.lastPathComponent : (folder as NSString).lastPathComponent),
                                 manager: manager(in: folder, root), scripts: contents.scripts)
        }
        return packages
    }

    /// Of the folder itself, or the nearest one above that says it.
    func manager(in folder: String, _ root: URL) -> PackageManager {
        var current = folder
        while true {
            let found: PackageManager?
            if let known = managers[current] { found = known } else {
                found = contents(current, root)?.manager ?? Self.lockedManager(in: Self.url(current, root))
                managers[current] = .some(found)
            }
            if let found { return found }
            if current.isEmpty { return .npm }
            current = Self.parent(current)
        }
    }

    private static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    private static func url(_ folder: String, _ root: URL) -> URL { folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true) }

    private static func lockedManager(in folder: URL) -> PackageManager? {
        PackageManager.lockFiles.first { access(folder.path + "/" + $0.name, F_OK) == 0 }?.manager
    }

    /// A link is not followed: it can lead out of the repository.
    private func contents(_ folder: String, _ root: URL) -> Contents? {
        let path = Self.url(folder, root).path + "/package.json"
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            known[path] = nil
            return nil
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= Self.sizeLimit else { return nil }
        let stamp = Stamp(inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
        if let known = known[path], known.stamp == stamp { return known.contents }
        parsed += 1
        let contents = (try? handle.readToEnd()).flatMap { $0 }.flatMap(Self.parse)
        known[path] = (stamp, contents)
        return contents
    }

    private static func parse(_ data: Data) -> Contents? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var result = Contents()
        result.name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        result.manager = (object["packageManager"] as? String).flatMap { PackageManager(rawValue: String($0.prefix { $0 != "@" })) }
        // A parsed object has no order, so the order comes from the text.
        let bytes = [UInt8](data)
        guard let (names, range) = scripts(in: bytes), let scripts = try? JSONSerialization.jsonObject(with: Data(bytes[range])) as? [String: Any]
        else { return result }
        var seen = Set<String>()
        for name in names where seen.insert(name).inserted {
            // A name like an option would be read as one.
            guard let command = scripts[name] as? String, !name.isEmpty, !name.hasPrefix("-") else { continue }
            result.scripts.append(.init(name: name, command: command))
            if result.scripts.count == scriptLimit { break }
        }
        return result
    }

    /// The keys of the top object's "scripts" and where that object is, in one pass over a text that is known to be valid JSON.
    private static func scripts(in bytes: [UInt8]) -> (names: [String], range: ClosedRange<Int>)? {
        var names: [String] = []
        var range: ClosedRange<Int>?, opened = 0
        var depth = 0, index = 0, isInScripts = false
        var key: String?
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                let start = index
                index += 1
                var isEscaped = false
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                    if bytes[index] == UInt8(ascii: "\\") {
                        isEscaped = true
                        index += 1
                    }
                    index += 1
                }
                guard index < bytes.count, depth == 1 || (isInScripts && depth == 2) else { break }
                var next = index + 1
                while next < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[next]) { next += 1 }
                guard next < bytes.count, bytes[next] == UInt8(ascii: ":") else { break }
                let name = isEscaped
                    ? (try? JSONSerialization.jsonObject(with: Data(bytes[start...index]), options: .fragmentsAllowed)) as? String
                    : String(decoding: bytes[(start + 1)..<index], as: UTF8.self)
                if depth == 1 { key = name } else if let name { names.append(name) }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                // The last one counts when the name is there twice, as for npm.
                if depth == 2, key == "scripts" {
                    isInScripts = true
                    opened = index
                    names = []
                }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 1 {
                    if isInScripts { range = opened...index }
                    isInScripts = false
                    key = nil
                }
            default: break
            }
            index += 1
        }
        return range.map { (names, $0) }
    }
}

extension GitClient {
    /// `untracked`: new files that the list of changes already knows. `files`: the paths of shell scripts.
    func scripts(untracked: [String], reader: PackageReader = PackageReader()) async throws -> (packages: [ScriptPackage], files: [String]) {
        let output = try await run(["ls-files", "-z", "--cached", "--deduplicate", "--", ":(glob)**/package.json"] + ShellScript.extensions.map { ":(glob)**/*.\($0)" })
        let all = Set(Self.splitFields(output) + untracked), shell = all.filter(ShellScript.isOne), packages = all.filter { ($0 as NSString).lastPathComponent == "package.json" }
        let root = layout.root
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let files = shell.sorted(by: PathOrder.names).filter { access(root.path + "/" + $0, F_OK) == 0 }.prefix(ShellScript.countLimit)
                continuation.resume(returning: (reader.read(Array(packages), in: root), Array(files)))
            }
        }
    }
}
