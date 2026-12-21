import Foundation
import VibeDiffCore

/// What Claude Code last said about each account: who is logged in. Shared by all windows.
final class AccountMonitor {
    static let changed = Notification.Name("VibeDiff.AccountMonitor.changed")

    struct Status: Equatable {
        var login: ClaudeLogin?
    }

    /// Asks by itself while chats are used.
    let isAutomatic: Bool
    private var statuses: [String: Status] = [:]

    init(isAutomatic: Bool = false) { self.isAutomatic = isAutomatic }

    subscript(account: ClaudeAccount?) -> Status { statuses[Self.id(account)] ?? Status() }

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

    func observe(_ work: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: Self.changed, object: self, queue: .main) { _ in MainActor.assumeIsolated(work) }
    }
}
