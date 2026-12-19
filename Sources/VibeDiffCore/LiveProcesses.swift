import Darwin
import Foundation

/// What the kernel says about processes that still run; a zombie counts as ended.
public enum LiveProcesses {
    private static let zombie: UInt32 = 5

    /// nil when the process has ended.
    public static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != zombie else { return nil }
        return info
    }

    /// Where a process works now.
    public static func folder(of pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The group's members that still run, at most 256.
    public static func members(of group: pid_t) -> [pid_t] {
        guard group > 1 else { return [] }
        var pids = [pid_t](repeating: 0, count: 256)
        // A count of pids, not bytes.
        let count = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, min(Int(count), pids.count))).filter { info($0) != nil }
    }
}

/// A process group known by its members' start times, so a process that later gets the same id is never taken for it.
struct ProcessGroupRecord: Equatable {
    struct Member: Equatable {
        let pid: pid_t
        let startSeconds: UInt64, startMicroseconds: UInt64
    }

    let group: pid_t
    let members: [Member]

    /// nil when the group has no live member.
    init?(group: pid_t) {
        let members = LiveProcesses.members(of: group).compactMap { Self.member($0, of: group) }
        guard !members.isEmpty else { return nil }
        self.group = group
        self.members = members
    }

    /// One of the recorded processes still runs in the group.
    var isAlive: Bool {
        members.contains { Self.member($0.pid, of: group) == $0 }
    }

    private static func member(_ pid: pid_t, of group: pid_t) -> Member? {
        guard let info = LiveProcesses.info(pid), pid_t(info.pbi_pgid) == group else { return nil }
        return Member(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }
}
