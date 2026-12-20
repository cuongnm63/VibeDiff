import Foundation

/// Files that differ from a commit, which is the one they can go back to.
public struct UncommittedFiles: Sendable {
    public let commit: String
    public let files: [ChangedFile]
}

extension GitClient {
    public func uncommittedFiles() async throws -> UncommittedFiles {
        let commit = try await headRevision()
        return UncommittedFiles(commit: commit, files: try await changedFiles(since: commit))
    }

    /// Stages the files as they are on disk.
    public func add(_ files: [ChangedFile], environment: [String: String]) async throws {
        try await add(files.map(\.path), environment: environment)
    }

    /// Puts files back to how they are in `commit`, on disk and in the index; one that is not in it goes away.
    /// `discard` gets a folder with the files as they were, before anything is changed.
    public func revert(_ files: [ChangedFile], to commit: String, environment: [String: String], discard: (URL) throws -> Void) async throws {
        let git = reading(with: environment)
        if operation() != nil { throw GitError(message: "A merge or rebase is still going on. Continue or abort it first.") }
        guard try await git.headRevision() == commit else {
            throw GitError(message: "Another commit is checked out by now. Nothing was reverted.")
        }
        guard !files.isEmpty else { throw GitError(message: "No file is chosen.") }
        let manager = FileManager.default, root = layout.root
        func exists(_ path: String) -> Bool {
            var info = stat()
            return lstat(root.path + "/" + path, &info) == 0 && [S_IFREG, S_IFLNK].contains(info.st_mode & S_IFMT)
        }
        let present = files.map(\.path).filter(exists)
        if !present.isEmpty {
            let holder = scratchDirectory.appendingPathComponent("vibediff-reverted-\(UUID().uuidString)")
            defer { try? manager.removeItem(at: holder) }
            let copies = holder.appendingPathComponent("Reverted in \(root.lastPathComponent)")
            for path in present {
                let copy = copies.appendingPathComponent(path)
                try manager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: root.appendingPathComponent(path), to: copy)
            }
            try discard(copies)
        }
        let new = files.filter(\.isUntracked), known = files.filter { !$0.isUntracked }
        if !known.isEmpty {
            try await change(["restore", "--source=\(commit)", "--staged", "--worktree"], on: known.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }, environment: environment)
        }
        for file in new where exists(file.path) { try manager.removeItem(at: root.appendingPathComponent(file.path)) }
    }
}
