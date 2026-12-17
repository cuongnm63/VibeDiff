import Foundation

/// Runs `work` one at a time. Requests that arrive during a run are merged into one more run.
public actor RefreshLoop {
    private let work: @Sendable () async -> Void
    private var running = false
    private var pending = false

    public init(_ work: @escaping @Sendable () async -> Void) {
        self.work = work
    }

    public func request() {
        if running {
            pending = true
            return
        }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        repeat {
            pending = false
            await work()
        } while pending
        running = false
    }
}
