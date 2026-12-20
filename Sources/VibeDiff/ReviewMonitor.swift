import AppKit
import VibeDiffCore

/// Does something again and again, at once when asked to, and more rarely while it fails. Never twice at the same time.
final class Poller {
    private static let longest: Duration = .seconds(300)
    /// nil: not at all.
    private let pause: () -> Duration?
    private let work: () async -> Bool
    private var task: Task<Void, Never>?
    private var isRunning = false
    private var needsAnother = false
    private var failures = 0
    private var last: ContinuousClock.Instant?

    init(pause: @escaping () -> Duration?, work: @escaping () async -> Bool) {
        self.pause = pause
        self.work = work
    }

    func runNow() {
        if isRunning { needsAnother = true } else { start(after: .zero) }
    }

    /// The pause may be another one now.
    func plan() {
        guard !isRunning else { return }
        guard let pause = pause() else {
            task?.cancel()
            task = nil
            return
        }
        let wait = min(pause * (1 << min(failures, 6)), max(pause, Self.longest))
        start(after: last.map { max(.zero, wait - (ContinuousClock.now - $0)) } ?? .zero)
    }

    func stop() {
        task?.cancel()
        task = nil
        needsAnother = false
    }

    private func start(after delay: Duration) {
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            isRunning = true
            let succeeded = await work()
            isRunning = false
            last = .now
            failures = succeeded ? 0 : failures + 1
            guard !Task.isCancelled else { return }
            if needsAnother {
                needsAnother = false
                start(after: .zero)
            } else {
                plan()
            }
        }
    }
}

/// The pull requests that wait for the user, and those on screen, kept up to date for all windows.
/// GitHub tells only servers when something changes, so this asks: often for what can be seen, rarely for the number on the icon.
final class ReviewMonitor {
    static let changed = Notification.Name("VibeDiff.ReviewMonitor.changed")
    private static let usedKey = "VibeDiff.usesReviews"
    private static let kept = 20

    struct Pauses {
        var list: Duration = .seconds(10)
        var open: Duration = .seconds(5)
        /// Behind another app, and for the number while the list is not shown.
        var idle: Duration = .seconds(60)
    }

    struct Files: Equatable {
        let commit, base: String
        let files: [PullRequestFile]
    }

    private(set) var inbox: ReviewInbox?
    /// Why the list is not up to date.
    private(set) var problem: GitHubProblem?
    private(set) var details: [PullRequestID: PullRequestDetails] = [:]
    private(set) var files: [PullRequestID: Files] = [:]
    private(set) var failures: [PullRequestID: GitHubProblem] = [:]
    /// What was typed and not sent.
    var drafts: [PullRequestID: String] = [:]
    struct LineDraft: Hashable { let id: PullRequestID, spot: CodeSpot }
    var lineDrafts: [LineDraft: String] = [:]

    private let connect: () async -> GitHubClient?
    private let storage: KeyValueStorage?
    private let isActive: () -> Bool
    private let pauses: Pauses
    private struct Interest { var list = false, pull: PullRequestID? }
    private var interests: [ObjectIdentifier: Interest] = [:]
    /// GitHub's search needs a moment to know about a review.
    private var answered: [PullRequestID: (state: ReviewState, date: ContinuousClock.Instant)] = [:]
    private var observers: [NSObjectProtocol] = []
    private lazy var listPoller = Poller(pause: { [weak self] in self?.listPause }, work: { [weak self] in await self?.readList() ?? true })
    private lazy var pullPoller = Poller(pause: { [weak self] in self?.pullPause }, work: { [weak self] in await self?.readPulls() ?? true })

    /// `storage` remembers that reviews are used at all: before that nothing is asked.
    init(storage: KeyValueStorage? = nil, pauses: Pauses = Pauses(), isActive: @escaping () -> Bool = { NSApp.isActive }, connect: @escaping () async -> GitHubClient? = { nil }) {
        self.storage = storage
        self.pauses = pauses
        self.isActive = isActive
        self.connect = connect
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.plan() }
            })
        }
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private(set) var isUsed: Bool {
        get { storage?.read(Self.usedKey) as? Bool ?? isUsedForNow }
        set { if let storage { storage.write(newValue, Self.usedKey) } else { isUsedForNow = newValue } }
    }
    private var isUsedForNow = false

    private func plan() {
        listPoller.plan()
        pullPoller.plan()
    }

    private var isListWatched: Bool { interests.values.contains { $0.list } }
    private var watchedPulls: Set<PullRequestID> { Set(interests.values.compactMap(\.pull)) }

    private var listPause: Duration? {
        guard isUsed, !interests.isEmpty else { return nil }
        let isSeen = isActive() && isListWatched
        // Nothing to wait for but the user.
        if problem == .notLoggedIn || problem == .notInstalled { return isSeen ? pauses.list : nil }
        return isSeen ? pauses.list : max(pauses.idle, pauses.list)
    }

    private var pullPause: Duration? { watchedPulls.isEmpty ? nil : isActive() ? pauses.open : max(pauses.idle, pauses.open) }

    /// What a window shows; a window that shows neither still has the number on its icon.
    func watch(_ window: AnyObject, list: Bool, pull: PullRequestID?) {
        let id = ObjectIdentifier(window), before = interests[id], new = Interest(list: list, pull: pull)
        guard before?.list != list || before?.pull != pull else { return }
        interests[id] = new
        if list { isUsed = true }
        if list, before?.list != true { listPoller.runNow() } else { listPoller.plan() }
        if pull != nil, before?.pull != pull { pullPoller.runNow() } else { pullPoller.plan() }
    }

    func forget(_ window: AnyObject) {
        interests[ObjectIdentifier(window)] = nil
        if interests.isEmpty { listPoller.stop() }
        pullPoller.plan()
    }

    func refresh() {
        listPoller.runNow()
        if !watchedPulls.isEmpty { pullPoller.runNow() }
    }

    func observe(_ work: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: Self.changed, object: self, queue: nil) { _ in MainActor.assumeIsolated(work) }
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }

    private static func problem(_ error: any Error) -> GitHubProblem { error as? GitHubProblem ?? .failed((error as? GitError)?.message ?? error.localizedDescription) }

    private func client() async throws -> GitHubClient {
        guard let client = await connect() else { throw GitHubProblem.notInstalled }
        return client
    }

    // MARK: Asking

    private func readList() async -> Bool {
        do {
            let found = withAnswers(try await client().inbox())
            guard found != inbox || problem != nil else { return true }
            (inbox, problem) = (found, nil)
            post()
            return true
        } catch {
            let found = Self.problem(error)
            if found != problem {
                problem = found
                post()
            }
            // These are not a server that should be left alone.
            return found == .notLoggedIn || found == .notInstalled
        }
    }

    private func withAnswers(_ inbox: ReviewInbox) -> ReviewInbox {
        answered = answered.filter { ContinuousClock.now - $0.value.date < .seconds(120) }
        return inbox.reviewed(answered.mapValues(\.state))
    }

    private func readPulls() async -> Bool {
        var succeeded = true
        for id in watchedPulls {
            do {
                try await read(id, with: try await client())
            } catch {
                succeeded = false
                let found = Self.problem(error)
                guard failures[id] != found else { continue }
                failures[id] = found
                post()
            }
        }
        return succeeded
    }

    @discardableResult
    private func read(_ id: PullRequestID, with client: GitHubClient) async throws -> PullRequestDetails {
        let found = try await client.details(of: id)
        if details[id] != found || failures[id] != nil {
            if details[id] == nil, details.count >= Self.kept, let old = details.keys.first(where: { !watchedPulls.contains($0) }) { (details[old], files[old]) = (nil, nil) }
            details[id] = found
            failures[id] = nil
            post()
        }
        if files[id]?.commit != found.headCommit || files[id]?.base != found.baseCommit {
            let list = try await client.files(of: found)
            files[id] = Files(commit: found.headCommit, base: found.baseCommit, files: list)
            post()
        }
        return found
    }

    // MARK: Answering

    /// `commit`: what the user looked at.
    func send(_ answer: ReviewAnswer, _ text: String, to id: PullRequestID, commit: String) async throws {
        let client = try await client()
        if answer != .comment {
            let now = try await read(id, with: client)
            guard now.headCommit == commit else {
                throw GitHubProblem.failed("New commits were pushed to this pull request in the meantime. Nothing was sent. Look at them, then answer again.")
            }
            guard now.summary.state == .open || now.summary.state == .draft else { throw GitHubProblem.failed("This pull request is not open any more. Nothing was sent.") }
        }
        try await client.send(answer, text, to: id, commit: commit)
        if drafts[id]?.trimmingCharacters(in: .whitespacesAndNewlines) == text { drafts[id] = nil }
        if answer != .comment {
            answered[id] = (answer == .approve ? .approved : .changesRequested, .now)
            if let inbox { self.inbox = withAnswers(inbox) }
            post()
        }
        refresh()
    }

    /// On lines of code, as an answer if there is a thread. Returns when the comment can be seen.
    func send(_ text: String, on spot: CodeSpot, answering thread: PullRequestThread?, of id: PullRequestID, commit: String) async throws {
        let client = try await client()
        if let thread { try await client.reply(text, to: thread.comments[0].id, of: id) } else { try await client.comment(text, on: spot, of: id, commit: commit) }
        lineDrafts[LineDraft(id: id, spot: spot)] = nil
        // It is sent: a failure to read is not one to send, and the next look will find it.
        _ = try? await read(id, with: client)
        pullPoller.runNow()
    }

    /// A file of a pull request, for the code view.
    func load(_ file: ChangedFile) async throws -> LoadedFile { try await client().load(file) }
}
