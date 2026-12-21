import Foundation
import VibeDiffCore

/// What Claude Code last said about each account: who is logged in, and how much of the plan is used. Shared by all windows.
final class AccountMonitor {
    static let changed = Notification.Name("VibeDiff.AccountMonitor.changed")
    /// Each answer takes a Claude Code of its own for a moment, and the server limits how often it may be asked.
    static let pause: Duration = .seconds(300)

    struct Status: Equatable {
        var login: ClaudeLogin?
        var usage: PlanUsage?
        var usageDate: Date?
    }

    /// Asks by itself while chats are used.
    let isAutomatic: Bool
    private var statuses: [String: Status] = [:]
    private var asked: [String: ContinuousClock.Instant] = [:]
    private var asking: Set<String> = []

    init(isAutomatic: Bool = false) { self.isAutomatic = isAutomatic }

    subscript(account: ClaudeAccount?) -> Status { statuses[Self.id(account)] ?? Status() }
    func isAskingUsage(of account: ClaudeAccount?) -> Bool { asking.contains(Self.id(account)) }

    private static func id(_ account: ClaudeAccount?) -> String { account?.id ?? "" }

    private func set(_ account: ClaudeAccount?, _ change: (inout Status) -> Void) {
        change(&statuses[Self.id(account), default: Status()])
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func readLogin(of account: ClaudeAccount?, with launch: ClaudeLaunch) async -> ClaudeLogin? {
        let login = await launch.using(account).login()
        if let login { set(account) { $0.login = login } }
        return login
    }

    /// Not again within `pause`, also after no answer.
    func readUsage(of account: ClaudeAccount?, pause: Duration = AccountMonitor.pause, launcher: @escaping ClaudeLaunch.Launcher) {
        let id = Self.id(account)
        guard !asking.contains(id), asked[id].map({ ContinuousClock.now - $0 >= pause }) ?? true else { return }
        asking.insert(id)
        asked[id] = .now
        Task {
            var usage: PlanUsage?
            if case .success(let launch) = await launcher(.continueLast) { usage = await launch.using(account).usage() }
            asking.remove(id)
            set(account) {
                guard let usage else { return }
                $0.usage = usage
                $0.usageDate = .now
            }
        }
    }

    func observe(_ work: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: Self.changed, object: self, queue: .main) { _ in MainActor.assumeIsolated(work) }
    }
}
