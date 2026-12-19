import Foundation

public enum PackageManager: String, Sendable, CaseIterable {
    case npm, yarn, pnpm, bun

    static let lockFiles: [(name: String, manager: PackageManager)] = [
        ("pnpm-lock.yaml", .pnpm), ("yarn.lock", .yarn), ("bun.lock", .bun), ("bun.lockb", .bun),
        ("package-lock.json", .npm), ("npm-shrinkwrap.json", .npm),
    ]
}

/// One script of one package; what the history keeps.
public struct ScriptID: Hashable, Sendable {
    /// Relative to the repository, "" for the top.
    public let folder: String
    public let name: String

    public init(folder: String, name: String) {
        self.folder = folder
        self.name = name
    }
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

    static let sizeLimit = 1_000_000
    static let countLimit = 500

    /// `paths` are `package.json` files relative to `root`; broken ones and ones without scripts are left out.
    static func read(_ paths: [String], in root: URL) -> [ScriptPackage] {
        var managers: [String: PackageManager?] = [:]
        func manager(in folder: String) -> PackageManager {
            var current = folder
            while true {
                let found: PackageManager?
                if let known = managers[current] { found = known } else {
                    found = declaredManager(in: url(current, root))
                    managers[current] = .some(found)
                }
                if let found { return found }
                if current.isEmpty { return .npm }
                current = parent(current)
            }
        }
        // By folder, the top first.
        return paths.map(parent).sorted(by: PathOrder.names).prefix(countLimit).compactMap { folder in
            guard let (object, text) = json(url(folder, root)) else { return nil }
            let scripts = scripts(object, text)
            guard !scripts.isEmpty else { return nil }
            let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ScriptPackage(folder: folder, name: name ?? (folder.isEmpty ? root.lastPathComponent : (folder as NSString).lastPathComponent),
                                 manager: manager(in: folder), scripts: scripts)
        }
    }

    private static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    private static func url(_ folder: String, _ root: URL) -> URL { folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true) }

    private static func json(_ folder: URL) -> (object: [String: Any], text: String)? {
        let file = folder.appendingPathComponent("package.json", isDirectory: false)
        guard let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int, size <= sizeLimit,
              let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (object, String(decoding: data, as: UTF8.self))
    }

    private static func declaredManager(in folder: URL) -> PackageManager? {
        if let declared = json(folder)?.object["packageManager"] as? String,
           let manager = PackageManager(rawValue: String(declared.prefix { $0 != "@" })) { return manager }
        return PackageManager.lockFiles.first {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name, isDirectory: false).path)
        }?.manager
    }

    /// A parsed object has no order, so the order is taken from where the names stand in the text.
    private static func scripts(_ object: [String: Any], _ text: String) -> [Script] {
        guard let scripts = object["scripts"] as? [String: Any] else { return [] }
        let start = text.range(of: #""scripts"\s*:\s*\{"#, options: .regularExpression)?.upperBound ?? text.startIndex
        let found = scripts.compactMap { name, command -> (position: String.Index, script: Script)? in
            // A name like an option would be read as one.
            guard let command = command as? String, !name.isEmpty, !name.hasPrefix("-") else { return nil }
            let pattern = "\"" + NSRegularExpression.escapedPattern(for: name) + #""\s*:"#
            let position = text.range(of: pattern, options: .regularExpression, range: start..<text.endIndex)?.lowerBound
            return (position ?? text.endIndex, Script(name: name, command: command))
        }
        return found.sorted { $0.position != $1.position ? $0.position < $1.position : $0.script.name < $1.script.name }.map(\.script)
    }
}

extension GitClient {
    /// `untracked`: new `package.json` files that the list of changes already knows.
    public func scriptPackages(untracked: [String]) async throws -> [ScriptPackage] {
        let output = try await run(["ls-files", "-z", "--cached", "--deduplicate", "--", ":(glob)**/package.json"])
        let tracked = Self.splitFields(output)
        let root = layout.root
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: ScriptPackage.read(Array(Set(tracked + untracked)), in: root))
            }
        }
    }
}
