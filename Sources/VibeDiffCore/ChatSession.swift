import Foundation

public enum ChatState: Equatable, Sendable { case notStarted, starting, running, ended }

/// One conversation: the `claude` process, the lines written to it, and the transcript built from what it says.
@MainActor public final class ChatSession {
    public typealias Launcher = @MainActor (ClaudeLaunch.Session) async -> Result<ClaudeLaunch, ClaudeLaunchError>

    /// Login environment (cached per app run, loaded again after a .notFound), repository root from GitClient, else folder,
    /// and the ClaudePath user default.
    public static func live(folder: URL) -> Launcher {
        { session in
            let root = (try? await GitClient.open(folder))?.layout.root ?? folder
            let environment = await LoginEnvironmentCache.environment()
            let result = ClaudeLaunch.prepare(folder: root, session: session, environment: environment,
                                              claudePath: UserDefaults.standard.string(forKey: "ClaudePath"))
            if case .failure(.notFound) = result { LoginEnvironmentCache.forget() }
            return result
        }
    }

    public private(set) var transcript: ChatTranscript
    public private(set) var state: ChatState = .notStarted
    public private(set) var sessionID: String?
    public var onChange: (([ChatChange]) -> Void)?
    public var onStateChange: (() -> Void)?

    private(set) var connection: ClaudeConnection?
    private let launcher: Launcher
    /// Written once the process runs, after `initialize`.
    private var waitingLines: [OutgoingMessage] = []
    /// One entry per message sent whose turn has not started yet: whether its bubble is queued.
    private var unstartedTurns: [Bool] = []
    /// Whether the running turn answers a message sent here; nil between turns.
    private(set) var turnIsOurs: Bool?

    public init(root: URL, launcher: @escaping Launcher) {
        transcript = ChatTranscript(root: root)
        self.launcher = launcher
    }

    /// A turn this session started has no result yet.
    public var isBusy: Bool { !unstartedTurns.isEmpty || turnIsOurs == true }

    public var hasOpenCard: Bool {
        transcript.items.contains { if case .card(_, .open) = $0.content { true } else { false } }
    }

    public var processID: pid_t? { connection?.pid }

    /// nil: a new session with a fresh lowercase UUID. `initialize` is the first line written.
    public func start(_ session: ClaudeLaunch.Session? = nil) {
        guard state == .notStarted || state == .ended else { return }
        let session = session ?? .new(id: UUID().uuidString.lowercased())
        switch session {
        case .new(let id), .resume(let id): sessionID = id
        case .continueLast: break
        }
        state = .starting
        onStateChange?()
        let launcher = self.launcher
        Task { [weak self] in
            let result = await launcher(session)
            self?.launched(result)
        }
    }

    public func send(_ text: String) {
        if state == .notStarted { start() }
        guard state == .starting || state == .running else { return }
        // Claude Code queues a message sent during any turn, also one it started by itself.
        let queued = isBusy || turnIsOurs != nil
        unstartedTurns.append(queued)
        emit(transcript.addUser(text, queued: queued))
        write(.user(text))
        onStateChange?()
    }

    public func answer(_ requestID: String, _ answer: PermissionAnswer, summary: String) {
        guard let connection else { return }
        let changes = transcript.answered(requestID: requestID, answer, summary: summary)
        guard !changes.isEmpty else { return }
        connection.send(.answer(requestID: requestID, answer))
        emit(changes)
    }

    /// The interrupt request; never a signal, which would end the process. Before the launch, drops the waiting messages.
    public func stop() {
        if state == .starting, !waitingLines.isEmpty {
            waitingLines = []
            unstartedTurns = []
            while case let changes = transcript.startNextQueued(), !changes.isEmpty { emit(changes) }
            emit(transcript.add(.note(.interrupted, "Interrupted")))
            onStateChange?()
            return
        }
        guard let connection, turnIsOurs != nil || !unstartedTurns.isEmpty else { return }
        _ = connection.request(.interrupt)
    }

    public func toggle(_ itemID: Int) {
        emit(transcript.toggle(itemID))
    }

    private func launched(_ result: Result<ClaudeLaunch, ClaudeLaunchError>) {
        guard state == .starting else { return }
        guard case .success(let launch) = result else { return ended() }
        transcript.root = launch.folder
        let connection = ClaudeConnection(launch)
        connection.onMessage = { [weak self] in self?.receive($0) }
        connection.onEnd = { [weak self] _, _ in self?.ended() }
        do { try connection.start() } catch { return ended() }
        self.connection = connection
        _ = connection.request(.initialize)
        waitingLines.forEach(connection.send)
        waitingLines = []
        state = .running
        onStateChange?()
    }

    private func receive(_ message: IncomingMessage) {
        switch message {
        case .sessionStarted(let info):
            sessionID = info.sessionID
            if unstartedTurns.isEmpty {
                turnIsOurs = false
            } else {
                turnIsOurs = true
                if unstartedTurns.removeFirst() { emit(transcript.startNextQueued()) }
            }
        case .conversationReset(let id):
            sessionID = id
        case .turnFinished:
            // A turn that failed before its init still ends the message it answered.
            if turnIsOurs == nil, !unstartedTurns.isEmpty, unstartedTurns.removeFirst() { emit(transcript.startNextQueued()) }
            turnIsOurs = nil
        default:
            break
        }
        emit(transcript.apply(message))
        switch message {
        case .sessionStarted, .conversationReset, .turnFinished: onStateChange?()
        default: break
        }
    }

    private func ended() {
        connection = nil
        waitingLines = []
        unstartedTurns = []
        turnIsOurs = nil
        state = .ended
        emit(transcript.processEnded())
        onStateChange?()
    }

    private func write(_ message: OutgoingMessage) {
        if let connection { connection.send(message) } else { waitingLines.append(message) }
    }

    private func emit(_ changes: [ChatChange]) {
        if !changes.isEmpty { onChange?(changes) }
    }
}

@MainActor private enum LoginEnvironmentCache {
    private static var loading: Task<[String: String], Never>?

    static func environment() async -> [String: String] {
        if let loading { return await loading.value }
        let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
        let task = Task { await LoginEnvironment.load(shell: shell, fallback: ProcessInfo.processInfo.environment) }
        loading = task
        return await task.value
    }

    static func forget() {
        loading = nil
    }
}
