import CoreServices
import Foundation
import os

/// Reports file system changes that can alter the changed file list. `onChange` runs on a private queue.
public final class RepoWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "VibeDiff.RepoWatcher")
    private let context: Context
    private let stream: FSEventStreamRef?

    public init(layout: RepoLayout, onChange: @escaping @Sendable () -> Void) {
        let context = Context(layout: layout, onChange: onChange)
        self.context = context

        var streamContext = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(context).toOpaque(),
            retain: nil,
            release: { info in if let info { Unmanaged<Context>.fromOpaque(info).release() } },
            copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        let stream = FSEventStreamCreate(
            nil, Self.callback, &streamContext, Self.watchedPaths(layout) as CFArray,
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

        private let layout: RepoLayout
        private let rootPath: [CChar]
        private let onChange: @Sendable () -> Void
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        init(layout: RepoLayout, onChange: @escaping @Sendable () -> Void) {
            self.layout = layout
            rootPath = layout.root.path.utf8CString.dropLast().map { $0 }
            self.onChange = onChange
        }

        func stop() { stopped.withLock { $0 = true } }

        func handle(count: Int, paths: UnsafePointer<UnsafePointer<CChar>>, flags: UnsafePointer<FSEventStreamEventFlags>) {
            for index in 0..<count where flags[index] & Self.lostEvents != 0 || isRelevant(paths[index]) {
                if !stopped.withLock({ $0 }) { onChange() }
                return
            }
        }

        func isRelevant(_ path: UnsafePointer<CChar>) -> Bool {
            if isInsideDependencyFolder(path) { return false }
            return layout.isRelevant(String(cString: path))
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
