import Foundation

public enum ChatState: Equatable, Sendable { case notStarted, starting, running, ended }

/// Why the chat cannot go on as it is; cleared by the next start.
public enum ChatProblem: Equatable, Sendable {
    case claudeNotFound
    case notLoggedIn
    /// exitCode nil: ended by a signal. errorOutput: the last lines of its stderr.
    case stopped(exitCode: Int32?, errorOutput: String)
    case failedToStart(String)
}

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
    /// From `initialize`, in the CLI's order.
    public private(set) var commands: [SlashCommand] = []
    public private(set) var models: [ModelChoice] = []
    /// The resolved model id, from `system/init` or `set_model`.
    public private(set) var model: String?
    public private(set) var permissionMode: PermissionMode?
    /// What the user chose last, also in another chat: every process of this one begins with it. nil: as Claude Code begins.
    public var wantedMode: PermissionMode?
    public var wantedModel: String?
    /// Requests for `wantedModel`, which another account may not have.
    private var silentRequests: Set<String> = []
    /// `initialize` has answered for the running process.
    public private(set) var hasInitialized = false
    /// Who Claude Code is logged in as.
    public private(set) var email: String?
    public private(set) var problem: ChatProblem?
    public var onChange: (([ChatChange]) -> Void)?
    public var onStateChange: (() -> Void)?

    private(set) var connection: ClaudeConnection?
    private let launcher: Launcher
    /// Written once the process runs, after `initialize`.
    private var waitingLines: [OutgoingMessage] = []
    private struct UnstartedTurn {
        let text: String, context: [ChatContext], queued: Bool
        /// The message's bubble.
        let itemID: Int
        var message: OutgoingMessage { .user(ChatContext.append(context, to: text), images: ChatContext.images(in: context)) }
    }
    /// One entry per message sent whose turn has not started yet.
    private var unstartedTurns: [UnstartedTurn] = []
    /// Whether the running turn answers a message sent here; nil between turns.
    private(set) var turnIsOurs: Bool?
    /// Control requests written by this session that wait for their response, by request id.
    private var openRequests: [String: ControlRequest] = [:]
    /// The session asked of the running launch.
    private var launchedSession: ClaudeLaunch.Session?
    /// A turn ran in this conversation, so a restart resumes it.
    private var hadTurn = false
    private var resumeTargetMissing = false
    private var isShutDown = false
    /// Groups of earlier processes that still had members, such as a command a crashed process left running.
    private var earlierGroups: [ProcessGroupRecord] = []
    /// Bubbles of messages whose process ended before their turn started, in order; a restart sends them.
    private var notSentItems: [Int] = []
    /// Counts launches, so the result of one that was replaced is dropped.
    private var launchCount = 0
    private var hasContinued = false
    /// Continue Last or Resume has put the earlier messages, or the note that they cannot be shown, in the transcript.
    private var historyLoaded = false
    /// Conversations this session started before Continue Last; never the one continued.
    private var replacedSessions: Set<String> = []

    /// Where `claude` runs: the opened folder, then the repository's top.
    private(set) var folder: URL
    /// Where Claude Code keeps the conversations, once it was started.
    private var configDirectory: URL?
    private var resumedFile: URL?
    /// What the conversation is called in the list it was chosen from.
    public private(set) var resumedTitle: String?
    private let open: OpenConversations

    public init(root: URL, open: OpenConversations = OpenConversations(), launcher: @escaping Launcher) {
        transcript = ChatTranscript(root: root)
        folder = root
        self.open = open
        self.launcher = launcher
        open.add(self)
    }

    /// A turn this session started has no result yet.
    public var isBusy: Bool { !unstartedTurns.isEmpty || turnIsOurs == true }

    public var hasOpenCard: Bool {
        transcript.items.contains { if case .card(_, .open) = $0.content { true } else { false } }
    }

    public var processID: pid_t? { connection?.pid }

    /// A message was taken by `send`.
    public private(set) var hasSentMessages = false

    /// It has messages, so Claude Code keeps it as a conversation.
    public var hasConversation: Bool { hasSentMessages || hasContinued }
    /// Continue Last was chosen and has not found its conversation yet.
    public var isFindingLast: Bool { hasContinued && !historyLoaded && state == .starting && launchedSession == .continueLast }
    /// The first message a person wrote, also one from earlier messages.
    public var firstMessage: String? {
        transcript.items.lazy.compactMap { if case .user(let text, _) = $0.content, !text.isEmpty { text } else { nil } }.first
    }

    /// Only once, and only before the first message.
    public var canContinueLast: Bool { !isShutDown && !hasSentMessages && !hasContinued }

    /// nil: a new session with a fresh lowercase UUID. `initialize` is the first line written.
    public func start(_ session: ClaudeLaunch.Session? = nil) {
        guard !isShutDown, state == .notStarted || state == .ended else { return }
        launch(session ?? .new(id: UUID().uuidString.lowercased()), withHistory: false)
    }

    /// Resumes the newest conversation of the folder and shows its earlier messages; without a transcript that can be
    /// found, `--continue` picks it. A process that has no messages yet is replaced.
    public func continueLast() {
        guard canContinueLast else { return }
        hasContinued = true
        if let sessionID { replacedSessions.insert(sessionID) }
        if let old = connection {
            endQuietly(old)
            dropProcess()
        }
        launch(.continueLast, withHistory: true)
    }

    /// The folder's conversations but this one, newest first.
    public func earlierConversations() async -> [EarlierConversation] {
        guard let configDirectory else { return [] }
        let found = await Task.detached(priority: .userInitiated) { [folder] in TranscriptHistory.conversations(configDirectory: configDirectory, cwd: folder) }.value
        return found.filter { !hasConversation || $0.id != sessionID }
    }

    /// Whether another chat of the app has it.
    public func isOpenElsewhere(_ conversation: EarlierConversation) -> Bool { open.hasOther(than: self, conversation.id) }

    /// Continues this conversation with its earlier messages. False when another chat has it, or this one has messages of its own.
    @discardableResult
    public func resume(_ conversation: EarlierConversation) -> Bool {
        guard canContinueLast, !isOpenElsewhere(conversation) else { return false }
        hasContinued = true
        (resumedFile, resumedTitle) = (conversation.file, conversation.title)
        if let old = connection {
            endQuietly(old)
            dropProcess()
        }
        launch(.resume(id: conversation.id), withHistory: true)
        return true
    }

    private func launch(_ session: ClaudeLaunch.Session, withHistory: Bool) {
        switch session {
        case .new(let id), .resume(let id): sessionID = id
        case .continueLast: sessionID = nil
        }
        launchedSession = session
        resumeTargetMissing = false
        problem = nil
        state = .starting
        launchCount += 1
        let count = launchCount
        onStateChange?()
        let launcher = self.launcher
        Task { [weak self] in
            var result = await launcher(session)
            if case .success(let launch) = result, let self, count == launchCount { (folder, configDirectory) = (launch.folder, launch.configDirectory) }
            if withHistory, case .resume = session, case .success(let launch) = result, let open = self?.open {
                // A chat that was just closed may still write to it.
                await open.lookUp(in: launch.folder) { [weak self] in await self?.loadResumed(count) }
            }
            if case .continueLast = session, case .success(let launch) = result, let open = self?.open {
                await open.lookUp(in: launch.folder) { [weak self] in
                    if let found = await self?.findLast(launch, count: count, withHistory: withHistory) { result = .success(found) }
                }
            }
            guard let self, count == self.launchCount else { return }
            launched(result)
        }
    }

    private func loadResumed(_ count: Int) async {
        guard count == launchCount, !isShutDown, let file = resumedFile else { return }
        let entries = await Task.detached(priority: .userInitiated) { (try? TranscriptHistory.entries(in: file)) ?? [] }.value
        guard count == launchCount, !isShutDown else { return }
        historyLoaded = true
        emit(transcript.load(entries))
    }

    /// The launch that continues the last conversation, except one that another chat has.
    private func findLast(_ launch: ClaudeLaunch, count: Int, withHistory: Bool) async -> ClaudeLaunch? {
        guard count == launchCount, !isShutDown else { return nil }
        var launch = launch
        let others = open.others(than: self, in: launch.folder)
        if withHistory {
            let excluded = replacedSessions.union(others.compactMap(\.self))
            let found = await Task.detached(priority: .userInitiated) { [launch] in Self.history(for: launch, excluding: excluded) }.value
            guard count == launchCount, !isShutDown else { return nil }
            historyLoaded = true
            if let found {
                launch.session = .resume(id: found.sessionID)
                sessionID = found.sessionID
                launchedSession = launch.session
                emit(transcript.load(found.entries))
                return launch
            }
            emit(others.isEmpty ? transcript.load([]) : transcript.add(.note(.info, "There is no other earlier conversation.")))
        }
        // `--continue` would take the conversation of another chat.
        if !others.isEmpty {
            let id = UUID().uuidString.lowercased()
            launch.session = .new(id: id)
            sessionID = id
            launchedSession = launch.session
        }
        return launch
    }

    /// Off the main actor: the file can be many megabytes. An unreadable file shows nothing and is still resumed.
    nonisolated private static func history(for launch: ClaudeLaunch,
                                             excluding: Set<String>) -> (sessionID: String, entries: [HistoryEntry])? {
        guard let latest = TranscriptHistory.latest(configDirectory: launch.configDirectory, cwd: launch.folder, excluding: excluding)
        else { return nil }
        return (latest.sessionID, (try? TranscriptHistory.entries(in: latest.file)) ?? [])
    }

    /// Returns false when the message was not taken: the process has ended and needs a restart first.
    @discardableResult
    public func send(_ text: String, context: [ChatContext] = []) -> Bool {
        // A new process reads the login again; the old one may keep stale credentials.
        if problem == .notLoggedIn { restart() }
        if state == .notStarted { start() }
        guard state == .starting || state == .running else { return false }
        hasSentMessages = true
        // Claude Code queues a message sent during any turn, also one it started by itself.
        let queued = isBusy || turnIsOurs != nil
        let changes = transcript.addUser(text, queued: queued, context: context)
        guard case .inserted(let index)? = changes.first else { return false }
        let turn = UnstartedTurn(text: text, context: context, queued: queued, itemID: transcript.items[index].id)
        unstartedTurns.append(turn)
        emit(changes)
        write(turn.message)
        onStateChange?()
        return true
    }

    /// Resumes the conversation when a turn ever ran in it, else launches as before: a new conversation only when the
    /// last launch was new. A running process gets end of input. Messages still waiting for their turn go to the new
    /// process in order.
    public func restart() {
        guard !isShutDown, state != .starting else { return }
        var carried: [UnstartedTurn] = []
        if let old = connection {
            endQuietly(old)
            carried = unstartedTurns
            dropProcess()
            emit(transcript.processEnded())
        }
        state = .ended
        if hadTurn, let sessionID {
            launch(.resume(id: sessionID), withHistory: false)
        } else if hasContinued, !historyLoaded, case .resume? = launchedSession, let sessionID {
            launch(.resume(id: sessionID), withHistory: true)
        } else if hasContinued, !historyLoaded {
            launch(.continueLast, withHistory: true)
        } else {
            switch launchedSession {
            // Before its first turn a resumed conversation is still that conversation.
            case .resume(let id)?: launch(.resume(id: id), withHistory: false)
            case .continueLast?: launch(.continueLast, withHistory: false)
            case .new?, nil: start()
            }
        }
        for id in notSentItems {
            guard let (text, newID, changes) = transcript.requeue(itemID: id) else { continue }
            emit(changes)
            let context = transcript.items.last { $0.id == newID }?.context ?? []
            carried.append(UnstartedTurn(text: text, context: context, queued: true, itemID: newID))
        }
        notSentItems = []
        unstartedTurns = carried
        waitingLines = carried.map(\.message)
        onStateChange?()
    }

    /// Sends again the message that an API error answered, after a restart when the process has ended.
    public func tryAgain(_ itemID: Int) {
        let items = transcript.items
        guard let index = items.lastIndex(where: { $0.id == itemID }), case .error(.api, _) = items[index].content,
              let (text, context) = items[..<index].reversed().lazy.compactMap({ item -> (String, [ChatContext])? in
                  if case .user(let text, _) = item.content { (text, item.context) } else { nil }
              }).first
        else { return }
        if state == .ended { restart() }
        send(text, context: context)
    }

    /// For a closing window: an interrupt if a turn runs, then end of input, and nothing starts again.
    /// Returns the process groups still to end: the running process's first, then earlier ones while their own members live.
    public func shutdown() -> [pid_t] {
        isShutDown = true
        waitingLines = []
        var groups = earlierGroups.filter(\.isAlive).map(\.group)
        if let connection {
            if turnIsOurs != nil || !unstartedTurns.isEmpty { _ = connection.request(.interrupt) }
            connection.closeInput()
            if let group = connection.processGroup { groups.insert(group, at: 0) }
        }
        groups = groups.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        open.closed(self, groups: groups)
        return groups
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

    /// Only the offered modes: one that allows everything is never set from here.
    public func setPermissionMode(_ mode: PermissionMode) {
        guard PermissionMode.offered.contains(mode) else { return }
        wantedMode = mode
        request(.setPermissionMode(mode))
    }

    public func setModel(_ value: String) {
        wantedModel = value
        request(.setModel(value))
    }

    public func toggle(_ itemID: Int) {
        emit(transcript.toggle(itemID))
    }

    public func toggleCall(_ id: String) { emit(transcript.toggleCall(id)) }

    private func launched(_ result: Result<ClaudeLaunch, ClaudeLaunchError>) {
        guard state == .starting, !isShutDown else { return }
        guard case .success(let launch) = result else {
            problem = .claudeNotFound
            return ended(nil, errorOutput: "")
        }
        transcript.root = launch.folder
        let connection = ClaudeConnection(launch)
        connection.onMessage = { [weak self] in self?.receive($0) }
        connection.onEnd = { [weak self] ending, errorOutput in self?.ended(ending, errorOutput: errorOutput) }
        do { try connection.start() } catch {
            problem = .failedToStart(Self.reason(error))
            return ended(nil, errorOutput: "")
        }
        self.connection = connection
        hasInitialized = false
        request(.initialize)
        // Before the messages that wait, so that they are answered with it.
        if let wantedMode, PermissionMode.offered.contains(wantedMode) { request(.setPermissionMode(wantedMode)) }
        if let wantedModel, let id = request(.setModel(wantedModel)) { silentRequests.insert(id) }
        waitingLines.forEach(connection.send)
        waitingLines = []
        state = .running
        onStateChange?()
    }

    func receive(_ message: IncomingMessage) {
        if case .turnFinished(let result) = message, result.startupFailureReason == "resume_target_not_found",
           launchedSession.map({ if case .new = $0 { false } else { true } }) == true {
            // Not a turn: the messages written to this process go to a new one.
            resumeTargetMissing = true
            connection?.closeInput()
            return
        }
        var loggedOut = false
        switch message {
        case .assistant(let block) where block.error == "authentication_failed" || block.apiError == "no_credential":
            loggedOut = true
        case .turnFinished(let result) where result.isError:
            let text = result.text ?? ""
            loggedOut = text.range(of: "run /login", options: .caseInsensitive) != nil || text.hasPrefix("Failed to authenticate")
        default:
            break
        }
        if loggedOut, problem != .notLoggedIn {
            problem = .notLoggedIn
            onStateChange?()
        }
        switch message {
        case .sessionStarted(let info):
            hadTurn = true
            sessionID = info.sessionID
            model = info.model
            permissionMode = info.permissionMode
            let known = Set(commands.map(\.name))
            commands += info.commands.filter { !known.contains($0) }.map { SlashCommand(name: $0) }
            if unstartedTurns.isEmpty {
                turnIsOurs = false
            } else {
                turnIsOurs = true
                if unstartedTurns.removeFirst().queued { emit(transcript.startNextQueued()) }
            }
        case .conversationReset(let id):
            sessionID = id
        case .status(_, let mode?) where mode != permissionMode:
            permissionMode = mode
            onStateChange?()
        case .response(let requestID, let result):
            responded(requestID, result)
        case .turnFinished:
            // A turn that failed before its init still ends the message it answered.
            if turnIsOurs == nil, !unstartedTurns.isEmpty, unstartedTurns.removeFirst().queued { emit(transcript.startNextQueued()) }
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

    @discardableResult
    private func request(_ request: ControlRequest) -> String? {
        guard let connection else { return nil }
        let id = connection.request(request)
        openRequests[id] = request
        return id
    }

    private func responded(_ requestID: String, _ result: Result<JSONValue, ControlError>) {
        guard let request = openRequests.removeValue(forKey: requestID) else { return }
        let isSilent = silentRequests.remove(requestID) != nil
        switch (request, result) {
        case (.initialize, .success(let value)):
            guard let info = InitializeInfo(value) else { return initializeFailed("Claude Code's answer could not be read.") }
            commands = info.commands
            models = info.models
            if let mode = info.permissionMode { permissionMode = mode }
            hasInitialized = true
            email = info.email
        case (.setPermissionMode, .success(let value)):
            if let mode = value["mode"]?.stringValue { permissionMode = PermissionMode(rawValue: mode) }
        case (.setModel, .success(let value)):
            if let resolved = value["model"]?.stringValue { model = resolved }
        case (.initialize, .failure(let error)):
            return initializeFailed(error.message)
        case (.setPermissionMode, .failure(let error)):
            emit(transcript.add(.note(.warning, "The mode was not changed: \(error.message)")))
        case (.setModel, .failure) where isSilent: break
        case (.setModel, .failure(let error)):
            emit(transcript.add(.note(.warning, "The model was not changed: \(error.message)")))
        default:
            return
        }
        onStateChange?()
    }

    /// The menus stay disabled; the note says why.
    private func initializeFailed(_ reason: String) {
        emit(transcript.add(.note(.warning, "Slash commands, modes and models are not available: \(reason)")))
    }

    /// ending nil: the process never ran.
    private func ended(_ ending: ClaudeConnection.Ending?, errorOutput: String) {
        if let group = connection?.processGroup { keep(group) }
        let unsent = unstartedTurns
        dropProcess()
        state = .ended
        emit(transcript.processEnded())
        if resumeTargetMissing, !isShutDown {
            emit(transcript.add(.note(.warning, "The earlier conversation could not be found. This is a new one.")))
            start()
            unstartedTurns = unsent
            waitingLines = unsent.map(\.message)
            onStateChange?()
            return
        }
        if !isShutDown {
            let changes = transcript.markNotSent(unsent.map(\.itemID))
            notSentItems += changes.compactMap { if case .updated(let index) = $0 { transcript.items[index].id } else { nil } }
            emit(changes)
        }
        if !isShutDown, problem != .notLoggedIn, let ending {
            switch ending {
            case .exited(let code): problem = .stopped(exitCode: code, errorOutput: errorOutput)
            case .signalled: problem = .stopped(exitCode: nil, errorOutput: errorOutput)
            }
        }
        onStateChange?()
    }

    /// End of input, and nothing more is heard from it.
    private func endQuietly(_ old: ClaudeConnection) {
        old.onMessage = { _ in }
        old.onEnd = { _, _ in }
        old.closeInput()
        if let group = old.processGroup { keep(group) }
    }

    private func dropProcess() {
        connection = nil
        openRequests = [:]
        hasInitialized = false
        waitingLines = []
        unstartedTurns = []
        turnIsOurs = nil
    }

    private func keep(_ group: pid_t) {
        earlierGroups = earlierGroups.filter(\.isAlive)
        if let record = ProcessGroupRecord(group: group) { earlierGroups.append(record) }
    }

    private static func reason(_ error: Error) -> String {
        if let error = error as? POSIXError { return String(cString: strerror(error.code.rawValue)) + "." }
        return error.localizedDescription
    }

    private func write(_ message: OutgoingMessage) {
        if let connection { connection.send(message) } else { waitingLines.append(message) }
    }

    private func emit(_ changes: [ChatChange]) {
        if !changes.isEmpty { onChange?(changes) }
    }
}
