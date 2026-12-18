import Dispatch
import Darwin

/// The processes a closed window leaves behind: a shell and its foreground job, or Claude Code and what it started.
nonisolated struct ProcessTeardown: Sendable {
    private static let zombie: UInt32 = 5
    static let gracePeriod = 0.5

    let shell: pid_t
    let group: pid_t?
    let signal: Int32
    /// Seconds the processes get to end by themselves before `signal`.
    let patience: Double

    init(shell: pid_t, group: pid_t?, signal: Int32 = SIGHUP, patience: Double = 0) {
        self.shell = shell
        self.group = group
        self.signal = signal
        self.patience = patience
    }

    // Group 0 and 1 and our own group must never be signalled.
    private var safeGroup: pid_t? {
        guard let group, group > 1, group != getpgrp() else { return nil }
        return group
    }

    private var shellIsOurChild: Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard shell > 1, proc_pidinfo(shell, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_status != Self.zombie && pid_t(info.pbi_ppid) == getpid()
    }

    private var liveGroupMembers: [pid_t] {
        guard let group = safeGroup else { return [] }
        var pids = [pid_t](repeating: 0, count: 256)
        // Unlike proc_listpids, this returns a count of pids, not bytes.
        let count = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        return pids.prefix(min(Int(count), pids.count)).filter { pid in
            guard pid > 1, pid != getpid() else { return false }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status != Self.zombie
        }
    }

    var isAlive: Bool { shellIsOurChild || !liveGroupMembers.isEmpty }

    func sendSignal() {
        send(signal)
    }

    func forceKill() {
        send(SIGKILL)
    }

    private func send(_ signal: Int32) {
        // A group id can be reused once the group is empty: only signal a group that still has members.
        if let group = safeGroup, !liveGroupMembers.isEmpty { killpg(group, signal) }
        if shellIsOurChild { kill(shell, signal) }
    }

    private struct Started {
        let id: Int
        let item: ProcessTeardown
        let start: ContinuousClock.Instant
    }

    @MainActor private static var pending: [Started] = []
    @MainActor private static var startedCount = 0
    // Off the main thread, which can be busy for seconds while the processes must end on time.
    private static let timers = DispatchQueue(label: "VibeDiff.ProcessTeardown", qos: .userInitiated)

    @MainActor private static func started(_ item: ProcessTeardown) -> Started {
        startedCount += 1
        return Started(id: startedCount, item: item, start: .now)
    }

    /// Waits `patience` while alive, sends `signal`, and kills what is left after the grace period, without blocking.
    /// Quitting finishes these first.
    @MainActor static func finishLater(_ items: [ProcessTeardown]) {
        for item in items {
            let entry = started(item)
            pending.append(entry)
            if item.patience == 0 {
                if item.isAlive { item.sendSignal() }
            } else {
                timers.asyncAfter(deadline: .now() + item.patience) { if item.isAlive { item.sendSignal() } }
            }
            timers.asyncAfter(deadline: .now() + item.patience + gracePeriod) {
                if item.isAlive { item.forceKill() }
                DispatchQueue.main.async { MainActor.assumeIsolated { pending.removeAll { $0.id == entry.id } } }
            }
        }
    }

    /// Termination path: finishes the given teardowns together with those still waiting after a window closed,
    /// each on its own schedule.
    @MainActor static func finishAll(including items: [ProcessTeardown]) {
        let all = pending + items.map(started)
        pending = []
        finish(all)
    }

    /// Blocks only while something is alive, and at most for the longest patience and the grace period:
    /// it returns right after the SIGKILL pass.
    @MainActor static func finish(_ items: [ProcessTeardown]) {
        finish(items.map(started))
    }

    private static func finish(_ items: [Started]) {
        guard !items.isEmpty else { return }
        func deadline(_ started: Started, grace: Double) -> ContinuousClock.Instant {
            started.start + .seconds(started.item.patience + grace)
        }
        var signalled = Array(repeating: false, count: items.count)
        var killed = signalled
        let end = items.map { deadline($0, grace: gracePeriod) }.max()!
        while true {
            let now = ContinuousClock.now
            for (index, started) in items.enumerated() {
                if !signalled[index], now >= deadline(started, grace: 0) {
                    signalled[index] = true
                    if started.item.isAlive { started.item.sendSignal() }
                }
                if !killed[index], now >= deadline(started, grace: gracePeriod) {
                    killed[index] = true
                    if started.item.isAlive { started.item.forceKill() }
                }
            }
            if !items.contains(where: \.item.isAlive) || now >= end { return }
            usleep(20_000)
        }
    }
}
