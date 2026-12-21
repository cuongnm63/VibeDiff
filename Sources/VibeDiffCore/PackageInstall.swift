import Foundation

extension PackageManager {
    /// What the package in this folder, or one above it, asks for or was locked with.
    public static func used(in folder: String, root: URL) -> PackageManager { PackageReader().manager(in: folder, root) }
}

extension GitClient {
    func tip(of branch: String) async throws -> String? {
        let commit = Self.text(try await run(["rev-parse", "--verify", "-q", "refs/heads/\(branch)"], allowedExitCodes: [0, 1]))
        return commit.isEmpty ? nil : commit
    }

    /// The folders to install packages in again: a `package.json` or lock file of theirs differs between the commits, and they had an install before.
    func installFolders(from old: String, to new: String) async throws -> [String] {
        guard old != new else { return [] }
        let names = ["package.json"] + PackageManager.lockFiles.map(\.name)
        let output = try await run(["diff-tree", "-r", "-z", "--name-only", "--no-renames", "--no-relative", old, new, "--"] + names.map { ":(glob)**/\($0)" })
        let changed = Set(Self.splitFields(output).map { ($0 as NSString).deletingLastPathComponent }).filter { !$0.split(separator: "/").contains("node_modules") }
        let root = layout.root
        func has(_ name: String, in folder: String) -> Bool { access(root.path + (folder.isEmpty ? "" : "/" + folder) + "/" + name, F_OK) == 0 }
        // The packages of a workspace are installed from the folder with its lock file.
        let folders = changed.map { folder in
            var current = folder
            while !PackageManager.lockFiles.contains(where: { has($0.name, in: current) }) {
                if current.isEmpty { return folder }
                current = (current as NSString).deletingLastPathComponent
            }
            return current
        }
        // Yarn can do without `node_modules`.
        return Set(folders).filter { has("package.json", in: $0) && (has("node_modules", in: $0) || has(".pnp.cjs", in: $0)) }.sorted(by: PathOrder.names)
    }
}
