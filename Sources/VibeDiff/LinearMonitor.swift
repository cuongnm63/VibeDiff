import AppKit
import VibeDiffCore

/// The user's issues in Linear, one for all windows. It asks only for what can be seen while the app is in front: Linear counts the requests and does not want to be asked often.
final class LinearMonitor {
    static let changed = Notification.Name("VibeDiff.LinearMonitor.changed")
    private static let kept = 20, usedKey = "VibeDiff.usesLinear"

    struct Pauses {
        var list: Duration = .seconds(60)
        var open: Duration = .seconds(30)
    }

    private(set) var inbox: LinearInbox?
    /// Why the list is not up to date.
    private(set) var problem: LinearProblem?
    /// By the number that was asked for.
    private(set) var details: [String: LinearDetails] = [:]
    private(set) var failures: [String: LinearProblem] = [:]
    /// What was typed and not sent.
    var drafts: [String: String] = [:]

    private let key: KeychainToken?
    private let storage: KeyValueStorage?
    private let connect: (_ key: String) async -> LinearClient
    private let isActive: () -> Bool
    private let pauses: Pauses
    private struct Interest: Equatable { var list = false, issue: String? }
    private var interests: [ObjectIdentifier: Interest] = [:]
    /// Branches whose issue was asked for; false when that failed.
    private var looked: [String: Bool] = [:]
    private var observers: [NSObjectProtocol] = []
    private lazy var listPoller = Poller(pause: { [weak self] in self?.listPause }, work: { [weak self] in await self?.readList() ?? true })
    private lazy var issuePoller = Poller(pause: { [weak self] in self?.issuePause }, work: { [weak self] in await self?.readIssues() ?? true })

    init(key: KeychainToken? = nil, storage: KeyValueStorage? = nil, pauses: Pauses = Pauses(), isActive: @escaping () -> Bool = { NSApp.isActive },
         connect: @escaping (_ key: String) async -> LinearClient = { LinearClient(key: $0, environment: [:]) }) {
        (self.key, self.storage, self.pauses, self.isActive, self.connect) = (key, storage, pauses, isActive, connect)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.looked = self?.looked.filter(\.value) ?? [:]
                    self?.plan()
                }
            })
        }
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    static func live(storage: KeyValueStorage) -> LinearMonitor {
        LinearMonitor(key: KeychainToken(name: "VibeDiff Linear"), storage: storage, connect: { LinearClient(key: $0, environment: await LoginEnvironmentCache.environment()) })
    }

    // MARK: The key

    /// A key was saved. Before that nothing is asked, not even the keychain.
    var isConnected: Bool { key != nil && storage?.read(Self.usedKey) as? Bool == true }
    /// Tests and previews have none.
    var canConnect: Bool { key != nil }

    /// Saves it only if Linear takes it.
    func connect(with new: String) async throws {
        guard let key else { return }
        _ = try await connect(new).viewer()
        do { try await key.write(new) } catch let error as ReviewProblem { throw LinearProblem.failed(error.text) }
        storage?.write(true, Self.usedKey)
        forgetAll()
        refresh()
    }

    func disconnect() async {
        storage?.write(nil, Self.usedKey)
        forgetAll()
        await key?.remove()
    }

    private func forgetAll() {
        (inbox, problem, details, failures, looked) = (nil, nil, [:], [:], [:])
        post()
    }

    private func client() async throws -> LinearClient {
        guard isConnected, let key = await key?.read() else { throw LinearProblem.notLoggedIn }
        return await connect(key)
    }

    // MARK: Who wants to see what

    private var watched: Set<String> { Set(interests.values.compactMap(\.issue)) }
    private var listPause: Duration? { isConnected && isActive() && problem != .notLoggedIn && interests.values.contains(where: \.list) ? pauses.list : nil }
    private var issuePause: Duration? { isConnected && isActive() && problem != .notLoggedIn && !watched.isEmpty ? pauses.open : nil }

    private func plan() {
        listPoller.plan()
        issuePoller.plan()
    }

    func watch(_ window: AnyObject, list: Bool, issue: String?) {
        let id = ObjectIdentifier(window), before = interests[id], new = Interest(list: list, issue: issue)
        guard before != new else { return }
        interests[id] = new
        guard isConnected else { return }
        if list, before?.list != true { listPoller.runNow() } else { listPoller.plan() }
        if issue != nil, before?.issue != issue { issuePoller.runNow() } else { issuePoller.plan() }
    }

    func forget(_ window: AnyObject) {
        interests[ObjectIdentifier(window)] = nil
        plan()
    }

    func refresh() {
        guard isConnected else { return }
        listPoller.runNow()
        if !watched.isEmpty { issuePoller.runNow() }
    }

    func observe(_ work: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: Self.changed, object: self, queue: nil) { _ in MainActor.assumeIsolated(work) }
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }
    private static func problem(_ error: any Error) -> LinearProblem { error as? LinearProblem ?? .failed(error.localizedDescription) }

    // MARK: Asking

    private func readList() async -> Bool {
        do {
            let found = try await client().inbox()
            guard found != inbox || problem != nil else { return true }
            (inbox, problem) = (found, nil)
            post()
            return true
        } catch {
            // It was disconnected meanwhile.
            guard isConnected else { return true }
            let found = Self.problem(error)
            if found != problem {
                problem = found
                post()
            }
            return found == .notLoggedIn
        }
    }

    private func readIssues() async -> Bool {
        var succeeded = true
        for number in watched {
            do { try await read(number) } catch {
                succeeded = false
                let found = Self.problem(error)
                guard isConnected, failures[number] != found else { continue }
                failures[number] = found
                post()
            }
        }
        return succeeded
    }

    private func read(_ number: String) async throws {
        let found = try await client().details(of: number)
        guard isConnected, details[number] != found || failures[number] != nil else { return }
        if details[number] == nil, details.count >= Self.kept, let old = details.keys.first(where: { !watched.contains($0) }) { details[old] = nil }
        details[number] = found
        failures[number] = nil
        post()
    }

    // MARK: The issue of a branch

    /// If it is known already; `look` asks for it.
    func issue(of branch: String) -> LinearIssue? {
        guard let inbox, let number = LinearIssue.number(in: branch, teams: inbox.teams) else { return nil }
        return details[number]?.issue ?? inbox.issues.first { $0.number == number }
    }

    /// Once for a branch, and only if its name could have the number of one.
    func look(for branch: String) {
        guard isConnected, looked[branch] == nil, branch.contains(/[A-Za-z][A-Za-z0-9]*-[0-9]/) else { return }
        looked[branch] = true
        Task {
            if inbox == nil { _ = await readList() }
            guard let inbox else { return looked[branch] = false }
            guard let number = LinearIssue.number(in: branch, teams: inbox.teams), issue(of: branch) == nil else { return }
            // There may be none with this number.
            do { try await read(number) } catch { looked[branch] = Self.problem(error) != .offline }
        }
    }

    /// To choose from; asked for each time.
    func projects() async throws -> [LinearProject] { try await client().projects() }

    // MARK: Changing, only when the user said so

    func setState(_ state: LinearState, of issue: LinearIssue) async throws {
        try await client().setState(state, of: issue)
        await readAgain(issue)
    }

    func comment(_ text: String, on issue: LinearIssue) async throws {
        try await client().comment(text, on: issue)
        drafts[issue.number] = nil
        await readAgain(issue)
    }

    /// It is done: a failure to read is not one to change.
    private func readAgain(_ issue: LinearIssue) async {
        try? await read(issue.number)
        refresh()
    }
}
