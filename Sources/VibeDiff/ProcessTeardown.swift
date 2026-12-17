import Dispatch
import Darwin

/// The processes left behind by a closed terminal: the shell and its foreground job.
struct ProcessTeardown: Sendable {
    private static let zombie: UInt32 = 5
    static let gracePeriod = 0.5

    let shell: pid_t
    let group: pid_t?

    init(shell: pid_t, group: pid_t?) {
        self.shell = shell
        self.group = group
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

    func hangUp() {
        if let group = safeGroup { killpg(group, SIGHUP) }
        if shellIsOurChild { kill(shell, SIGHUP) }
    }

    func forceKill() {
        // The group id may have been recycled since the hangup: only signal a group that still has members.
        if let group = safeGroup, !liveGroupMembers.isEmpty { killpg(group, SIGKILL) }
        if shellIsOurChild { kill(shell, SIGKILL) }
    }

    private static var pending: [ProcessTeardown] = []

    /// Kills what is still alive after the grace period without blocking. Quitting finishes these first.
    static func finishLater(_ items: [ProcessTeardown], after delay: Double = gracePeriod) {
        pending += items
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            for item in items where item.isAlive { item.forceKill() }
            pending.removeAll { done in items.contains { $0.shell == done.shell && $0.group == done.group } }
        }
    }

    /// Termination path: finishes the given teardowns together with those still waiting after a window closed.
    static func finishAll(including items: [ProcessTeardown]) {
        let all = pending + items
        pending = []
        finish(all)
    }

    /// Blocks for at most `grace` plus a short wait after SIGKILL, and only while something is alive.
    static func finish(_ items: [ProcessTeardown], grace: Double = gracePeriod) {
        func waitUntilDead(_ seconds: Double) {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while items.contains(where: \.isAlive), ContinuousClock.now < deadline { usleep(20_000) }
        }
        waitUntilDead(grace)
        for item in items where item.isAlive { item.forceKill() }
        waitUntilDead(0.2)
    }
}
