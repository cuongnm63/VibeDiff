import Foundation

/// A line that `ProjectModel.open` asks to show. Asking twice for the same line gives two different requests.
public struct LineRequest: Equatable, Sendable {
    public let path: String
    /// 1-based; nil for the file as a whole.
    public let line: Int?
    let number: Int
    /// Whether full file mode is shown for it; nil leaves the mode as it is.
    public let showsWhole: Bool?

    init(path: String, line: Int?, number: Int, showsWhole: Bool?) {
        (self.path, self.line, self.number, self.showsWhole) = (path, line, number, showsWhole)
    }

    /// For a view that has no model to ask.
    public init(path: String, line: Int) { self.init(path: path, line: line, number: 0, showsWhole: true) }
}

public enum GitActivity: Equatable, Sendable {
    case switching, merging, rebasing, continuing, aborting, fetching, checking, pushing, committing, adding, reverting, pulling, updatingSubmodules, stashing, working

    public var canStop: Bool { [.fetching, .checking, .pushing, .committing, .pulling, .updatingSubmodules].contains(self) }
}

/// The changed file list, the selected file and its loaded diff. All state changes on the main actor.
@MainActor
public final class ProjectModel {
    public enum Baseline: Sendable, CaseIterable { case uncommitted, sinceOpened }
    /// What `sinceOpened` compares with.
    public enum OpenedRevision: Equatable, Sendable { case commit(String), noCommits }

    public static let notARepositoryMessage = "This folder is not a git repository. Open a repository to see changes."

    typealias Loader = @Sendable (GitClient, ChangedFile, String) async throws -> LoadedFile

    public let folder: URL
    /// In the order of `changeTree`.
    public private(set) var files: [ChangedFile] = []
    public private(set) var changeTree = ChangeFolder.empty
    /// Editors keep them, and they say nothing about the project.
    public nonisolated static let editorFolders: Set<String> = [".idea", ".vscode"]
    /// Whether `files` has those that git does not know yet.
    public var showsUnversioned = true {
        didSet { if showsUnversioned != oldValue { start() } }
    }
    private var listedUnversioned = true
    /// Those that git does not know yet, also while they are not in `files`.
    public private(set) var unversioned: [ChangedFile] = []
    public var allChanges: [ChangedFile] { listedUnversioned ? files : files + unversioned }

    /// A conflict is never hidden.
    public func lists(_ file: ChangedFile) -> Bool { file.isConflicted || !Self.isEditors(file) && (showsUnversioned || !file.isUntracked) }

    public static func isEditors(_ file: ChangedFile) -> Bool { file.path.split(separator: "/").dropLast().contains { editorFolders.contains(String($0)) } }

    /// All files, only while `showsAllFiles`.
    public private(set) var fileTree: FileTree?
    public private(set) var packages: [ScriptPackage] = []
    /// The paths of the shell scripts.
    public private(set) var shellScripts: [String] = []
    public var hasScripts: Bool { !packages.isEmpty || !shellScripts.isEmpty }
    /// False until `packages` was read once: until then an empty list says nothing.
    public private(set) var hasReadPackages = false
    private let packageReader = PackageReader()
    public var showsAllFiles = false {
        didSet {
            guard showsAllFiles != oldValue else { return }
            if showsAllFiles { start() } else { fileTree = nil }
        }
    }
    /// False until git has answered once: until then an empty list says nothing.
    public private(set) var hasList = false
    /// False while `files` still belongs to another baseline.
    public var isListCurrent: Bool { hasList && listedBaseline == baseline }
    /// The list as git gave it, which `files` and `changeTree` were made from.
    private var listed: [ChangedFile] = []
    public private(set) var loaded: LoadedFile?
    /// Why the list could not be refreshed.
    public private(set) var errorMessage: String?
    /// Why the selected file could not be loaded; a new selection resets it.
    public private(set) var selectionFailure: String?
    public var displayedError: String? { errorMessage ?? selectionFailure }
    public private(set) var repositoryName: String
    /// The repository's top folder; nil until it is open.
    public var root: URL? { client?.layout.root }
    public var onUpdate: (() -> Void)?
    /// Another branch was switched to, here or elsewhere, and the packages of these folders differ there. Without folders, an earlier question is void.
    public var onInstall: ((_ branch: String, _ folders: [String]) -> Void)?
    /// The packages are still those of this commit: whether to install others was not answered.
    private var unansweredCommit: String?
    public func answeredInstall() { unansweredCommit = nil }
    /// `base` is what the list was compared with when `commit` was read.
    private var settled: (branch: String, commit: String, base: String?)?
    private var settling: (branch: String, task: Task<Void, Never>)?
    private var comparedHead: String?
    /// A branch that is left again sooner, as Claude Code may do, installs nothing.
    var settleTime: Duration = .seconds(2)
    /// nil until the repository is open.
    public private(set) var head: GitHead?
    /// A merge or rebase that waits for the user.
    public private(set) var operation: GitOperation?
    /// See `GitClient.operationID`.
    public private(set) var operationID: String?
    /// The git action that runs now; one at a time.
    public private(set) var activity: GitActivity?
    private var stopper: GitStopper?
    /// How many commits the current branch lacks of the one it follows, as far as the last fetch knows.
    public private(set) var newCommits = 0
    private var quiet: (stopper: GitStopper, task: Task<Bool, Never>)?
    private var quietlyFetched: (branch: String?, at: ContinuousClock.Instant)?
    var switchEnvironment: () async -> [String: String] = { await LoginEnvironmentCache.environment() }
    /// nil until the repository is open.
    public private(set) var openedRevision: OpenedRevision?
    /// Whether HEAD moved since opening, so `sinceOpened` may show changes that `uncommitted` does not; kept up to date by `uncommitted`.
    public private(set) var hasCommitsSinceOpened = false
    /// The last line asked for by `open`, until another file is selected.
    public private(set) var lineRequest: LineRequest?
    private var lineRequestCount = 0

    /// Whether the user chose the file on screen, rather than passing by it: then it stays when it leaves the list.
    public private(set) var keepsSelection = false

    public func keepSelection() {
        guard currentSelection != nil, !keepsSelection else { return }
        keepsSelection = true
        notify()
    }

    /// The file on screen. One that was opened from a search may be outside `files`; its status is then `unchanged`.
    public var selection: ChangedFile? {
        get { currentSelection }
        set {
            onChoose?()
            guard newValue != currentSelection || lineRequest != nil else { return }
            lineRequest = nil
            select(newValue)
        }
    }

    /// Shows a file, at a 1-based line if there is one. A file outside the list of changes is shown without hunks and stays outside the list.
    /// `showsWhole`: see `LineRequest`.
    public func open(path: String, line: Int? = nil, showsWhole: Bool? = true) {
        onChoose?()
        lineRequestCount += 1
        lineRequest = LineRequest(path: path, line: line, number: lineRequestCount, showsWhole: showsWhole)
        select(files.first { $0.path == path } ?? ChangedFile(path: path, status: .unchanged))
    }

    /// A version that is in no list, at a line; the mode stays as it is.
    public func open(_ file: ChangedFile, line: Int) {
        onChoose?()
        lineRequestCount += 1
        lineRequest = LineRequest(path: file.id, line: line, number: lineRequestCount, showsWhole: nil)
        select(file)
    }

    private func select(_ file: ChangedFile?) {
        if file != currentSelection {
            saveText()
            if file?.id != currentSelection?.id { draft = nil }
            if file?.id != currentSelection?.id { keepsSelection = false }
            if let currentSelection { kept.keep(currentSelection, loaded) }
            currentSelection = file
            // Shown at once; the answer of git takes its place if it is another one.
            loaded = file.flatMap { kept.loaded($0, in: root) }
            selectionFailure = nil
            let serial = beginLoad()
            if let file { Task { await reloadFromScratch(file, serial: serial) } }
        }
        notify()
    }

    private var kept = KeptFiles()
    /// For a file whose tab is gone.
    public func forget(_ id: String) { kept.forget(id) }

    // MARK: Typing

    private var draft: Draft?
    private var saving: Task<Void, Never>?
    /// After the last letter.
    var saveDelay: Duration = .milliseconds(500)
    /// Typed text that is not in its file, because someone else changed that meanwhile or it cannot be written.
    public var onUnsaved: ((UnsavedText) -> Void)?

    public func canEdit(_ file: ChangedFile) -> Bool { file.revision == nil && file.status != .deleted }
    public var isEdited: Bool { draft != nil }

    /// Changes the file on screen, which is saved a moment later. nil when it is another one on disk by now: it is read again.
    public func edit(_ edit: TextEdit, in screen: FileDiff? = nil) throws -> FileDiff? {
        guard let root, let file = currentSelection, canEdit(file), case .diff(let shown)? = loaded else { return nil }
        if draft?.path != file.path || draft?.isSaved == true && draft?.text != shown.new { draft = nil }
        if draft == nil {
            draft = try Draft(path: file.path, url: root.appendingPathComponent(file.path), text: shown.new)
            guard draft != nil else { start(); return nil }
        }
        // An empty file is shown with a line, which becomes real with the first letter.
        let new = (shown.new.count == 0 ? screen ?? shown : shown).applying(edit)
        draft?.text = new.new
        draft?.isSaved = false
        // What is on its way belongs to the text of before.
        _ = beginLoad()
        loaded = .diff(new)
        saving?.cancel()
        saving = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            if !Task.isCancelled { self?.saveText() }
        }
        return new
    }

    /// At once, before something else reads the file.
    public func saveText() {
        saving?.cancel()
        saving = nil
        guard var draft, !draft.isSaved else { return }
        let data = draft.data
        do {
            guard try Data(contentsOf: draft.url) == draft.disk else { throw GitError(message: "It was changed by someone else while you typed.") }
            try UnsavedText.write(data, to: draft.url)
            (draft.disk, draft.isSaved) = (data, true)
            self.draft = draft
            start()
        } catch {
            // The question is about this text; the window goes on with what is on disk.
            self.draft = nil
            start()
            onUnsaved?(UnsavedText(path: draft.path, problem: (error as? GitError)?.message ?? error.localizedDescription, url: draft.url, data: data))
        }
    }

    /// Whether a version that was read may replace the one on screen.
    private func accepts(_ result: LoadedFile) -> Bool {
        guard let draft else { return true }
        guard draft.isSaved else { return false }
        if case .diff(let diff) = result, diff.new == draft.text { return true }
        // Read before the last save.
        if (try? Data(contentsOf: draft.url)) == draft.disk { return false }
        self.draft = nil
        return true
    }

    /// A file was asked for, also one that is selected already.
    public var onChoose: (() -> Void)?

    /// After every look at the disk, also when nothing in this model changed.
    public var onRefreshed: (() -> Void)?

    /// See `GitClient.usages`.
    public func usages(of definitions: [CodeDefinition], in tree: SyntaxTree, path: String) async throws -> [CodeUsages] {
        guard let client else { throw CancellationError() }
        return try await client.usages(of: definitions, in: tree, path: path)
    }

    /// Asks the repository something that changes nothing.
    public func read<T>(_ question: (GitClient) async throws -> T) async throws -> T {
        guard let client else { throw GitError(message: errorMessage ?? "The repository is still opening. Try again in a moment.") }
        return try await question(client)
    }

    /// The commit that the lines of the old side are from.
    public var baseCommit: String? { baseline == .sinceOpened ? openedHead : "HEAD" }

    @discardableResult
    public func checkOut(_ commit: String) async throws -> SwitchNotice? {
        try await during(.switching) { try await $0.checkOut(commit, environment: $1) }
    }

    @discardableResult
    public func createBranch(_ name: String, at commit: String) async throws -> SwitchNotice? {
        try await during(.switching) { try await $0.createBranch(name, at: commit, environment: $1) }
    }

    /// See `GitClient.search`.
    public func search(_ text: String, options: SearchOptions? = nil, limit: Int = 500) async throws -> [SearchMatch] {
        guard let client else { throw GitError(message: errorMessage ?? "The repository is still opening. Try again in a moment.") }
        return try await client.search(text, options: options, limit: limit)
    }

    /// All files as they are now, also while `showsAllFiles` is off.
    public func allFiles() async throws -> FileTree {
        guard let client else { throw GitError(message: errorMessage ?? "The repository is still opening. Try again in a moment.") }
        return try await client.fileTree()
    }

    /// See `GitClient.branches`.
    public func branches() async throws -> [Branch] {
        guard let client else { throw GitError(message: errorMessage ?? "The repository is still opening. Try again in a moment.") }
        return try await client.branches()
    }

    /// These throw what git said when it refused, and when another one still runs; see `GitClient` for the results.
    @discardableResult
    public func switchTo(_ branch: Branch) async throws -> SwitchNotice? {
        try await during(.switching) { try await $0.switchTo(branch, environment: $1) }
    }

    public func merge(_ branch: Branch, into current: String) async throws -> GitResult {
        try await during(.merging) { try await $0.merge(branch, into: current, environment: $1) }
    }

    public func rebase(_ current: String, onto branch: Branch) async throws -> GitResult {
        try await during(.rebasing) { try await $0.rebase(onto: branch, current: current, environment: $1) }
    }

    /// `id`: the `operationID` that the user was asked about.
    public func continueOperation(_ id: String?) async throws -> GitResult {
        try await during(.continuing) { try await $0.continueOperation(id, environment: $1) }
    }

    public func abortOperation(_ id: String?) async throws {
        try await during(.aborting) { try await $0.abortOperation(id, environment: $1) }
    }

    /// These files as they are on disk, and nothing else that is staged.
    public func commit(_ files: [ChangedFile], message: String, amends: Bool = false) async throws {
        let stopper = GitStopper(), head = head
        try await during(.committing, stopper: stopper) { try await $0.commit(files, message: message, on: head, amends: amends, environment: $1, stopper: stopper) }
    }

    public func uncommittedFiles() async throws -> UncommittedFiles { try await read { try await $0.uncommittedFiles() } }

    public func add(_ files: [ChangedFile]) async throws {
        try await during(.adding) { try await $0.add(files, environment: $1) }
    }

    /// Tests have a folder of their own for it.
    public var moveToTrash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// What the files were goes to the Trash.
    public func revert(_ files: [ChangedFile], to commit: String) async throws {
        try await during(.reverting) { try await $0.revert(files, to: commit, environment: $1, discard: moveToTrash) }
    }

    /// Files or folders, by their paths in the repository.
    public func delete(_ paths: [String]) throws {
        guard let root else { return }
        defer { start() }
        // An empty path would be the project itself.
        for path in paths where !path.isEmpty { try moveToTrash(root.appendingPathComponent(path)) }
    }

    /// Copies files and folders from anywhere into a folder of the project, "" for the top. Returns the paths of the copies.
    public func paste(_ items: [URL], into folder: String) async throws -> [String] {
        guard let root else { return [] }
        defer { start() }
        let copies = try await Task.detached { try FileCopies.copy(items, into: folder.isEmpty ? root : root.appendingPathComponent(folder)) }.value
        return copies.map { (folder.isEmpty ? "" : folder + "/") + $0.lastPathComponent }
    }

    public struct Moved: Sendable {
        /// nil: it came from outside the project.
        public let from: String?
        public let to: String
    }

    /// Moves files and folders into a folder of the project. Those that git knows it is told about, so that it sees a new name and not a new file.
    public func move(_ items: [URL], into folder: String) async throws -> (moved: [Moved], isInGit: Bool) {
        guard let root, let client else { return ([], true) }
        saveText()
        let top = root.resolvingSymlinksInPath().path + "/"
        let old = items.map { item -> String? in
            let path = item.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(item.lastPathComponent).path
            return path.hasPrefix(top) ? String(path.dropFirst(top.count)) : nil
        }
        for (submodule, _) in client.hasSubmodules ? try await client.recordedSubmodules() : [] where old.contains(where: { $0.map { (submodule + "/").hasPrefix($0 + "/") } == true }) {
            throw GitError(message: "The submodule \u{201C}\(submodule)\u{201D} can only be moved with git mv.")
        }
        let unknown = Set(allChanges.filter(\.isUntracked).map(\.path)), tree = fileTree
        let known = old.map { path in path.map { tree?.files(at: $0) ?? [] }?.filter { !unknown.contains($0) } ?? [] }
        defer { start() }
        let places = try await Task.detached { try FileCopies.move(items, into: folder.isEmpty ? root : root.appendingPathComponent(folder)) }.value
        var moved: [Moved] = [], new: [ChangedFile] = []
        for (index, place) in places.enumerated() {
            let path = (folder.isEmpty ? "" : folder + "/") + place.lastPathComponent
            moved.append(Moved(from: old[index], to: path))
            guard let from = old[index], from != path else { continue }
            new += known[index].map { path + $0.dropFirst(from.count) }
                .filter { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }.map { ChangedFile(path: $0, status: .added) }
        }
        guard !new.isEmpty else { return (moved, true) }
        // The files are moved either way.
        return (moved, (try? await add(new)) != nil)
    }

    public func fetch() async throws {
        let stopper = GitStopper()
        try await during(.fetching, stopper: stopper) { try await $0.fetch(environment: $1, stopper: stopper) }
    }

    public func pushPlan() async throws -> PushPlan? {
        let stopper = GitStopper()
        return try await during(.checking, stopper: stopper) { try await $0.pushPlan(environment: $1, stopper: stopper) }
    }

    public func push(_ plan: PushPlan) async throws {
        let stopper = GitStopper()
        try await during(.pushing, stopper: stopper) { try await $0.push(plan, environment: $1, stopper: stopper) }
    }

    /// Any other work, in the repository or in one of its submodules. What can be stopped has to pass the stopper on.
    @discardableResult
    public func git<T>(_ activity: GitActivity, in submodule: String? = nil, _ work: (GitClient, [String: String], GitStopper) async throws -> T) async throws -> T {
        let stopper = GitStopper()
        return try await during(activity, stopper: stopper) { client, environment in
            try await work(try await client.repository(submodule), environment, stopper)
        }
    }

    /// Ends a fetch, push or commit, which then throws a `CancellationError`.
    public func stopActivity() { stopper?.stop() }

    private func during<T>(_ activity: GitActivity, stopper: GitStopper? = nil,
                           _ work: (GitClient, [String: String]) async throws -> T) async throws -> T {
        guard let client else { throw GitError(message: errorMessage ?? "The repository is still opening. Try again in a moment.") }
        guard self.activity == nil else { throw GitError(message: "Another git action is still running. Try again when it is done.") }
        saveText()
        self.activity = activity
        self.stopper = stopper
        notify()
        defer {
            self.activity = nil
            self.stopper = nil
            operation = client.operation()
            operationID = client.operationID()
            notify()
            start()
        }
        // Two fetches at once would refuse each other the references.
        if let quiet {
            quiet.stopper.stop()
            _ = await quiet.task.value
        }
        return try await work(client, await switchEnvironment())
    }

    // MARK: What is new on the remote

    /// Asks the remote of the current branch, unless that was done in the last minutes. What fails says nothing: nobody asked for it.
    /// Returns whether it fetched.
    @discardableResult
    public func fetchQuietly(every interval: Duration = .seconds(300)) async -> Bool {
        if let quiet { return await quiet.task.value }
        guard let client, !stopped, activity == nil, case .branch(let name)? = head else { return false }
        if let last = quietlyFetched, last.branch == name, .now - last.at < interval { return false }
        let before = quietlyFetched, stopper = GitStopper()
        quietlyFetched = (name, .now)
        let task = Task { [weak self] in
            guard let remote = try? await client.pullSource().remote, let environment = await self?.switchEnvironment() else { return false }
            do { try await client.fetchQuietly(remote, environment: environment, stopper: stopper) } catch is CancellationError {
                self?.quietlyFetched = before
                return false
            } catch { return false }
            return true
        }
        quiet = (stopper, task)
        let did = await task.value
        quiet = nil
        if did { await countNew(); flush() }
        return did
    }

    private func countNew() async {
        guard let client, !stopped else { return }
        guard case .branch(let name)? = head else { return set(\.newCommits, 0) }
        guard let counts = try? await client.newCounts(onlyOf: name), head == .branch(name) else { return }
        set(\.newCommits, counts["refs/heads/" + name] ?? 0)
    }

    public var baseline: Baseline = .uncommitted {
        didSet {
            guard baseline != oldValue else { return }
            baselineEpoch += 1
            kept.removeAll()
            // That of a pull request compares with neither.
            if currentSelection?.revision?.pullRequest == nil { _ = beginLoad() }
            Task { await loop.request() }
        }
    }

    private let loader: Loader
    private let scratchDirectory: URL?
    private var currentSelection: ChangedFile?
    private var client: GitClient?
    private var openedHead: String?
    private(set) var watcher: RepoWatcher?
    /// Watches a folder that is no repository yet.
    private var waiting: RepoWatcher?
    private(set) var openAttempts = 0
    var beforeFirstHead: (@MainActor () async -> Void)?
    private var baselineEpoch = 0
    /// The baseline that `files` belongs to.
    private var listedBaseline = Baseline.uncommitted
    private var loadSerial = 0
    private var dirty = false
    private var stopped = false
    private lazy var loop = RefreshLoop { [weak self] in
        await self?.refresh()
        await self?.followBranch()
        await self?.countNew()
        await self?.refreshLists()
        await self?.refreshed()
    }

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
        saveText()
        stopped = true
        stopActivity()
        quiet?.stopper.stop()
        onUpdate = nil
        onInstall = nil
        settling?.task.cancel()
        onRefreshed = nil
        watcher = nil
        waiting = nil
        client = nil
        baselineEpoch += 1
        kept.removeAll()
        _ = beginLoad()
    }

    public var isWatching: Bool { watcher != nil }
    var isWaitingForRepository: Bool { waiting != nil }

    /// A folder that was not a repository when opened becomes one later (`git init`). Asked by the watch on the folder, and
    /// by the window when it gets focus, which also notices a repository that appears in a parent folder.
    public func retryIfNotOpened() {
        if client == nil, !stopped { start() }
    }

    private func notify() {
        dirty = false
        onUpdate?()
    }

    private func refreshed() { onRefreshed?() }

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
        let tree: ChangeFolder
        let showsUnversioned: Bool
        do {
            client = try await openedClient()
            if let head = try? await client.head() { set(\.head, head) }
            set(\.operation, client.operation())
            operationID = client.operationID()
            base = try await baseRevision(client, baseline)
            list = try await client.changedFiles(since: base)
            showsUnversioned = self.showsUnversioned
            tree = list == listed && showsUnversioned == listedUnversioned ? changeTree : await Self.tree(of: list.filter(lists))
        } catch {
            guard epoch == baselineEpoch else { return }
            if self.client == nil { waitForRepository() }
            // An old list stays next to an error, but not one that answers another question.
            if listedBaseline != baseline {
                show([], tree: .empty)
                leaveList()
            }
            set(\.errorMessage, message(for: error, comparingWith: baseline))
            flush()
            // A file outside the list needs no comparison, so it goes on following the disk.
            if let client = self.client, let file = currentSelection, file.status == .unchanged {
                await reload(file, client: client, base: "", serial: beginLoad())
            }
            return
        }
        guard epoch == baselineEpoch else { return }

        let wasEmpty = files.isEmpty
        set(\.repositoryName, client.layout.root.lastPathComponent)
        if listedUnversioned != showsUnversioned {
            listedUnversioned = showsUnversioned
            listed = []
            dirty = true
        }
        show(list, tree: tree)
        set(\.hasList, true)
        listedBaseline = baseline
        comparedHead = baseline == .uncommitted ? base : nil
        if baseline == .uncommitted { set(\.hasCommitsSinceOpened, base != openedHead) }
        set(\.errorMessage, nil)
        // A version of the past is in no list and never changes.
        if let current = currentSelection, current.revision == nil {
            if let match = files.first(where: { $0.path == current.path }) {
                set(\.currentSelection, match)
            } else if let renamed = files.first(where: { $0.oldPath == current.path }) {
                set(\.currentSelection, renamed)
                set(\.loaded, nil)
                set(\.selectionFailure, nil)
            } else {
                leaveList()
            }
        } else if currentSelection == nil, wasEmpty, let first = files.first {
            currentSelection = first
            dirty = true
        }

        // One from GitHub takes longer than the pause between two looks at the disk, so it is not asked for again.
        guard let file = currentSelection, file.revision == nil || loaded == nil && file.revision?.pullRequest == nil else {
            flush()
            return
        }
        let serial = beginLoad()
        // The list is shown before the possibly slower diff arrives.
        flush()
        await reload(file, client: client, base: base, serial: serial)
    }

    // MARK: Another branch

    private func followBranch() async {
        guard let client, !stopped else { return }
        // On the way, as in a rebase: compared once it is on a branch again.
        guard case .branch(let name)? = head, operation == nil else { return stopSettling() }
        if let settled, settled.branch != name {
            guard settling?.branch != name else { return }
            stopSettling()
            let task = Task { [weak self, settleTime] in
                try? await Task.sleep(for: settleTime)
                if !Task.isCancelled { await self?.settle(on: name) }
            }
            settling = (name, task)
        } else {
            stopSettling()
            if let base = settled?.base, base == comparedHead { return }
            let base = comparedHead
            // Not HEAD, which may be on another branch by now.
            if let commit = try? await client.tip(of: name) { settled = (name, commit, base) }
        }
    }

    private func stopSettling() {
        settling?.task.cancel()
        settling = nil
    }

    private func settle(on name: String) async {
        settling = nil
        guard let client, let old = settled, (try? await client.head()) == .branch(name), client.operation() == nil,
              let commit = try? await client.tip(of: name), !stopped else { return }
        settled = (name, commit, nil)
        let installed = unansweredCommit ?? old.commit
        guard let folders = try? await client.installFolders(from: installed, to: commit), !stopped, !folders.isEmpty || unansweredCommit != nil else { return }
        unansweredCommit = folders.isEmpty ? nil : installed
        onInstall?(name, folders)
    }

    private func show(_ list: [ChangedFile], tree: ChangeFolder) {
        guard list != listed else { return }
        listed = list
        set(\.changeTree, tree)
        set(\.files, tree.allFiles)
        set(\.unversioned, list.filter { $0.isUntracked && !Self.isEditors($0) })
    }

    /// After the changes, which matter more. A pull can add files without changing that list, so this asks every time.
    private func refreshLists() async {
        guard let client, !stopped else { return }
        let new = listed.filter { $0.status != .deleted && (($0.path as NSString).lastPathComponent == "package.json" || ShellScript.isOne($0.path)) }.map(\.path)
        if let found = try? await client.scripts(untracked: new, reader: packageReader) {
            set(\.packages, found.packages)
            set(\.shellScripts, found.files)
        }
        hasReadPackages = true
        if showsAllFiles, let tree = try? await client.fileTree(), showsAllFiles {
            set(\.fileTree, tree)
            // It stayed on screen as one of all files, and is not one of them any more.
            if let file = currentSelection, file.status == .unchanged, lineRequest == nil, !tree.contains(file.path) { clearSelection() }
        }
        if !stopped { flush() }
    }

    /// Away from the main thread: sorting 20,000 files takes about 0.1 s.
    @concurrent private nonisolated static func tree(of list: [ChangedFile]) async -> ChangeFolder {
        ChangeFolder.tree(of: list)
    }

    /// The selected file is not in the list any more. One that was chosen stays on screen, outside the list; so does one
    /// with all files shown, until their list says that it is gone.
    private func leaveList() {
        if currentSelection?.revision != nil { return }
        if lineRequest != nil || showsAllFiles || keepsSelection {
            set(\.currentSelection, currentSelection.map { ChangedFile(path: $0.path, status: .unchanged) })
        } else {
            clearSelection()
        }
    }

    private func clearSelection() {
        set(\.currentSelection, nil)
        keepsSelection = false
        set(\.loaded, nil)
        set(\.selectionFailure, nil)
        _ = beginLoad()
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
        await apply(file, serial: serial) { try await loader(client, file, base) }
    }

    private func apply(_ file: ChangedFile, serial: Int, _ load: () async throws -> LoadedFile) async {
        do {
            let result = try await load()
            guard serial == loadSerial, currentSelection?.id == file.id, accepts(result) else { return }
            set(\.loaded, result)
            set(\.selectionFailure, nil)
        } catch {
            guard serial == loadSerial else { return }
            set(\.selectionFailure, Self.message(for: error))
        }
        flush()
    }

    private func waitForRepository() {
        guard waiting == nil else { return }
        waiting = RepoWatcher(waitingIn: URL(fileURLWithPath: GitClient.realPath(folder.path))) { [weak self] in
            Task { await self?.retryIfNotOpened() }
        }
        // The repository may have appeared between the failed try and the start of the watch.
        start()
    }

    private func openedClient() async throws -> GitClient {
        if let client { return client }
        openAttempts += 1
        var opened = try await GitClient.open(folder)
        guard !stopped else { throw CancellationError() }
        await beforeFirstHead?()
        if let scratchDirectory { opened.scratchDirectory = scratchDirectory }
        let commit = try await opened.headCommit()
        let head = if let commit { commit } else { try await opened.headRevision() }
        // stop() may have run while git was working.
        guard !stopped else { throw CancellationError() }
        client = opened
        waiting = nil
        openedHead = head
        openedRevision = commit.map { .commit($0) } ?? .noCommits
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

    private func message(for error: Error, comparingWith baseline: Baseline) -> String {
        let text = Self.message(for: error)
        guard baseline == .sinceOpened, case .commit(let opened)? = openedRevision, text.contains("bad object \(opened)") else { return text }
        return "The commit from when this project was opened (\(opened.prefix(7))) is no longer in the repository. Choose Uncommitted to go on."
    }

    private static func message(for error: Error) -> String {
        if let problem = error as? ReviewProblem { return problem.text }
        guard let error = error as? GitError else { return error.localizedDescription }
        return error.message.contains("not a git repository") ? notARepositoryMessage : error.message
    }
}
