import Foundation

/// The changed file list, the selected file and its loaded diff. All state changes on the main actor.
@MainActor
public final class ProjectModel {
    public enum Baseline: Sendable { case uncommitted, sinceOpened }

    public static let notARepositoryMessage = "This folder is not a git repository. Open a repository to see changes."

    typealias Loader = @Sendable (GitClient, ChangedFile, String) async throws -> LoadedFile

    public let folder: URL
    public private(set) var files: [ChangedFile] = []
    public private(set) var loaded: LoadedFile?
    /// Why the list could not be refreshed.
    public private(set) var errorMessage: String?
    /// Why the selected file could not be loaded; a new selection resets it.
    public private(set) var selectionFailure: String?
    public var displayedError: String? { errorMessage ?? selectionFailure }
    public private(set) var repositoryName: String
    public var onUpdate: (() -> Void)?

    public var selection: ChangedFile? {
        get { currentSelection }
        set {
            guard newValue != currentSelection else { return }
            currentSelection = newValue
            loaded = nil
            selectionFailure = nil
            let serial = beginLoad()
            if let newValue { Task { await reloadFromScratch(newValue, serial: serial) } }
            notify()
        }
    }

    public var baseline: Baseline = .uncommitted {
        didSet {
            guard baseline != oldValue else { return }
            baselineEpoch += 1
            _ = beginLoad()
            Task { await loop.request() }
        }
    }

    public var groups: [ChangeGroup] { ChangeGrouping.group(files, rootName: repositoryName) }

    private let loader: Loader
    private let scratchDirectory: URL?
    private var currentSelection: ChangedFile?
    private var client: GitClient?
    private var openedHead: String?
    private(set) var watcher: RepoWatcher?
    var beforeFirstHead: (@MainActor () async -> Void)?
    private var baselineEpoch = 0
    private var loadSerial = 0
    private var dirty = false
    private var stopped = false
    private lazy var loop = RefreshLoop { [weak self] in await self?.refresh() }

    public convenience init(folder: URL) {
        self.init(folder: folder) { client, file, base in try await client.load(file, since: base) }
    }

    /// `scratchDirectory` lets tests keep git's temporary index copies away from the shared temporary folder.
    init(folder: URL, scratchDirectory: URL? = nil, loader: @escaping Loader) {
        self.folder = folder
        self.scratchDirectory = scratchDirectory
        self.loader = loader
        repositoryName = folder.lastPathComponent
    }

    public func start() {
        Task { await loop.request() }
    }

    /// Stops watching and ignores results that are still on their way. The model cannot be started again.
    public func stop() {
        stopped = true
        onUpdate = nil
        watcher = nil
        client = nil
        baselineEpoch += 1
        _ = beginLoad()
    }

    public var isWatching: Bool { watcher != nil }

    /// A folder that was not a repository when opened becomes one later (`git init`); no polling, the window asks when it gets focus.
    public func retryIfNotOpened() {
        if client == nil, !stopped { start() }
    }

    private func notify() {
        dirty = false
        onUpdate?()
    }

    private func flush() {
        if dirty { notify() }
    }

    private func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<ProjectModel, T>, _ value: T) {
        guard self[keyPath: keyPath] != value else { return }
        self[keyPath: keyPath] = value
        dirty = true
    }

    private func beginLoad() -> Int {
        loadSerial += 1
        return loadSerial
    }

    private func refresh() async {
        guard !stopped else { return }
        let epoch = baselineEpoch
        let baseline = baseline
        let client: GitClient
        let base: String
        let list: [ChangedFile]
        do {
            client = try await openedClient()
            base = try await baseRevision(client, baseline)
            list = try await client.changedFiles(since: base)
        } catch {
            guard epoch == baselineEpoch else { return }
            set(\.errorMessage, Self.message(for: error))
            flush()
            return
        }
        guard epoch == baselineEpoch else { return }

        let rootName = client.layout.root.lastPathComponent
        let ordered = ChangeGrouping.group(list, rootName: rootName).flatMap(\.files)
        let wasEmpty = files.isEmpty
        set(\.repositoryName, rootName)
        set(\.files, ordered)
        set(\.errorMessage, nil)
        if let current = currentSelection {
            if let match = ordered.first(where: { $0.path == current.path }) {
                currentSelection = match
            } else {
                currentSelection = nil
                loaded = nil
                selectionFailure = nil
                dirty = true
                _ = beginLoad()
            }
        } else if wasEmpty, let first = ordered.first {
            currentSelection = first
            dirty = true
        }

        guard let file = currentSelection else {
            flush()
            return
        }
        let serial = beginLoad()
        // The list is shown before the possibly slower diff arrives.
        flush()
        await reload(file, client: client, base: base, serial: serial)
    }

    private func reloadFromScratch(_ file: ChangedFile, serial: Int) async {
        guard let client else { return }
        do {
            let base = try await baseRevision(client, baseline)
            await reload(file, client: client, base: base, serial: serial)
        } catch {
            guard serial == loadSerial else { return }
            set(\.selectionFailure, Self.message(for: error))
            flush()
        }
    }

    /// Applies the result only if no newer load was started meanwhile.
    private func reload(_ file: ChangedFile, client: GitClient, base: String, serial: Int) async {
        do {
            let result = try await loader(client, file, base)
            guard serial == loadSerial, currentSelection?.path == file.path else { return }
            set(\.loaded, result)
            set(\.selectionFailure, nil)
        } catch {
            guard serial == loadSerial else { return }
            set(\.selectionFailure, Self.message(for: error))
        }
        flush()
    }

    private func openedClient() async throws -> GitClient {
        if let client { return client }
        var opened = try await GitClient.open(folder)
        guard !stopped else { throw CancellationError() }
        await beforeFirstHead?()
        if let scratchDirectory { opened.scratchDirectory = scratchDirectory }
        let head = try await opened.headRevision()
        // stop() may have run while git was working.
        guard !stopped else { throw CancellationError() }
        client = opened
        openedHead = head
        let loop = loop
        let git = opened
        watcher = RepoWatcher(layout: opened.layout, onChange: { Task { await loop.request() } },
                              hasUnignored: { await git.hasUnignoredPaths($0) })
        return opened
    }

    private func baseRevision(_ client: GitClient, _ baseline: Baseline) async throws -> String {
        switch baseline {
        case .uncommitted: try await client.headRevision()
        case .sinceOpened:
            if let openedHead { openedHead } else { try await client.headRevision() }
        }
    }

    private static func message(for error: Error) -> String {
        guard let error = error as? GitError else { return error.localizedDescription }
        return error.message.contains("not a git repository") ? notARepositoryMessage : error.message
    }
}
