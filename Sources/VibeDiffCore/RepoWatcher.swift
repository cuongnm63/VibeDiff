import CoreServices
import Foundation
import os

/// Reports file system changes that can alter the changed file list. `onChange` runs on a private queue.
public final class RepoWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "VibeDiff.RepoWatcher")
    private let context: Context
    private let stream: FSEventStreamRef?

    public convenience init(layout: RepoLayout, onChange: @escaping @Sendable () -> Void,
                            hasUnignored: (@Sendable ([String]) async -> Bool)? = nil) {
        self.init(Context(layout: layout, onChange: onChange, hasUnignored: hasUnignored), paths: Self.watchedPaths(layout))
    }

    /// Waits for a repository in a folder that has none: reports only `.git` itself and what is directly in it.
    convenience init(waitingIn folder: URL, onChange: @escaping @Sendable () -> Void) {
        let git = folder.appendingPathComponent(".git")
        let layout = RepoLayout(root: folder, gitDirectory: git, commonDirectory: git)
        let context = Context(layout: layout, onChange: onChange, hasUnignored: nil) { path in
            path == git.path || (path as NSString).deletingLastPathComponent == git.path
        }
        self.init(context, paths: [folder.path])
    }

    private init(_ context: Context, paths: [String]) {
        self.context = context

        var streamContext = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(context).toOpaque(),
            retain: nil,
            release: { info in if let info { Unmanaged<Context>.fromOpaque(info).release() } },
            copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        let stream = FSEventStreamCreate(
            nil, Self.callback, &streamContext, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
        self.stream = stream
        guard let stream else {
            Unmanaged.passUnretained(context).release()
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        context.stop()
        guard let stream else { return }
        nonisolated(unsafe) let owned = stream
        // Callbacks already queued run first and see `stopped`; the stream, which owns the context, is freed last.
        queue.async {
            FSEventStreamStop(owned)
            FSEventStreamInvalidate(owned)
            FSEventStreamRelease(owned)
        }
    }

    /// The git directories usually sit inside the root; watching them again would report every event twice.
    static func watchedPaths(_ layout: RepoLayout) -> [String] {
        var result: [String] = []
        for path in [layout.root.path, layout.gitDirectory.path, layout.commonDirectory.path].sorted(by: { $0.count < $1.count })
        where !result.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            result.append(path)
        }
        return result
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        Unmanaged<Context>.fromOpaque(info).takeUnretainedValue()
            .handle(count: count, paths: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), flags: flags)
    }

    final class Context: @unchecked Sendable {
        private static let lostEvents = UInt32(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
        /// A batch this large is not worth a question: refreshing is cheaper than listing the paths for git.
        static let askLimit = 500

        private let isRelevantPath: @Sendable (String) -> Bool
        private let rootPath: [CChar]
        private let gitPrefixes: [String]
        private let onChange: @Sendable () -> Void
        private let hasUnignored: (@Sendable ([String]) async -> Bool)?
        private let stopped = OSAllocatedUnfairLock(initialState: false)
        // `asking` is true from the first queued path until the queue is seen empty, so no path waits without a worker.
        private let queue = OSAllocatedUnfairLock(initialState: (pending: Set<String>(), asking: false))

        init(layout: RepoLayout, onChange: @escaping @Sendable () -> Void, hasUnignored: (@Sendable ([String]) async -> Bool)?,
             isRelevantPath: (@Sendable (String) -> Bool)? = nil) {
            self.isRelevantPath = isRelevantPath ?? { layout.isRelevant($0) }
            rootPath = layout.root.path.utf8CString.dropLast().map { $0 }
            gitPrefixes = [layout.gitDirectory.path, layout.commonDirectory.path]
            self.onChange = onChange
            self.hasUnignored = hasUnignored
        }

        func stop() { stopped.withLock { $0 = true } }

        func handle(count: Int, paths: UnsafePointer<UnsafePointer<CChar>>, flags: UnsafePointer<FSEventStreamEventFlags>) {
            var workTreePaths: [String] = []
            for index in 0..<count {
                if flags[index] & Self.lostEvents != 0 { return refresh() }
                guard let path = relevantPath(paths[index]) else { continue }
                if hasUnignored == nil || isInGitDirectories(path) { return refresh() }
                workTreePaths.append(path)
                if workTreePaths.count > Self.askLimit { return refresh() }
            }
            if !workTreePaths.isEmpty { enqueue(workTreePaths) }
        }

        func isRelevant(_ path: UnsafePointer<CChar>) -> Bool { relevantPath(path) != nil }

        private func relevantPath(_ path: UnsafePointer<CChar>) -> String? {
            if isInsideDependencyFolder(path) { return nil }
            let string = String(cString: path)
            return isRelevantPath(string) ? string : nil
        }

        private func isInGitDirectories(_ path: String) -> Bool {
            gitPrefixes.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        /// Everything gathered so far is covered by the refresh that follows.
        private func refresh() {
            queue.withLock { $0.pending = [] }
            if !stopped.withLock({ $0 }) { onChange() }
        }

        private func enqueue(_ paths: [String]) {
            let startWorker = queue.withLock { state -> Bool in
                state.pending.formUnion(paths)
                if state.asking { return false }
                state.asking = true
                return true
            }
            if startWorker { Task { await drain() } }
        }

        private func drain() async {
            while true {
                let batch = queue.withLock { state -> [String] in
                    let batch = Array(state.pending)
                    state.pending = []
                    if batch.isEmpty { state.asking = false }
                    return batch
                }
                if batch.isEmpty || stopped.withLock({ $0 }) { return }
                if batch.count > Self.askLimit {
                    refresh()
                } else if let hasUnignored, await hasUnignored(batch) {
                    refresh()
                }
            }
        }

        /// Cheap check that runs before `RepoLayout.isRelevant`, for the many paths a package install reports.
        private func isInsideDependencyFolder(_ path: UnsafePointer<CChar>) -> Bool {
            let length = rootPath.count
            guard strncmp(path, rootPath, length) == 0, path[length] == 0x2F else { return false }
            var cursor = UnsafePointer<CChar>(path + length)
            while let found = strstr(cursor, "/node_modules") {
                let after = found[13]
                if after == 0x2F || after == 0 { return true }
                cursor = UnsafePointer(found + 1)
            }
            return false
        }
    }
}
