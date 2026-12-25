import AppKit
import VibeDiffCore

/// The panes of the project without the chat: the lists and the code.
final class ProjectSplitViewController: NSSplitViewController {
    static let defaultChangesWidth: CGFloat = 240

    let changesItem: NSSplitViewItem
    private let store: WindowLayoutStore
    var onCollapse: () -> Void = {}
    private var persists = false
    private var observation: NSKeyValueObservation?

    init(changes: NSViewController, code: NSViewController, store: WindowLayoutStore) {
        self.store = store
        changesItem = NSSplitViewItem(viewController: changes)
        super.init(nibName: nil, bundle: nil)

        splitView = IslandSplitView()
        changesItem.minimumThickness = 160
        changesItem.canCollapse = true
        changesItem.holdingPriority = NSLayoutConstraint.Priority(260)
        let codeItem = NSSplitViewItem(viewController: code)
        codeItem.minimumThickness = 300
        codeItem.canCollapse = false
        addSplitViewItem(changesItem)
        addSplitViewItem(codeItem)
        splitView.isVertical = true
        observation = changesItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.saveCollapsed() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func restoreLayout() {
        splitView.setPosition(store.changesWidth ?? Self.defaultChangesWidth, ofDividerAt: 0)
        splitView.layoutSubtreeIfNeeded()
        changesItem.isCollapsed = store.changesCollapsed
        persists = true
    }

    private func saveCollapsed() {
        onCollapse()
        if persists { store.changesCollapsed = changesItem.isCollapsed }
    }

    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect,
                            ofDividerAt dividerIndex: Int) -> NSRect {
        splitView.grabArea(of: drawnRect)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        // A width below the minimum is a collapse animation in flight.
        let width = changesItem.viewController.view.frame.width
        if persists, !changesItem.isCollapsed, width >= changesItem.minimumThickness { store.changesWidth = width }
    }
}

/// The panes of the project, the pull requests or the issues, one in place of the other.
final class ScreensViewController: NSViewController {
    private let project, reviews, issues: NSViewController
    fileprivate(set) var shown = SidebarViewController.Content.changes { didSet { showScreen() } }

    init(project: NSViewController, reviews: NSViewController, issues: NSViewController) {
        (self.project, self.reviews, self.issues) = (project, reviews, issues)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = NSView()
        for screen in [project, reviews, issues] {
            addChild(screen)
            screen.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(screen.view)
            NSLayoutConstraint.activate([
                screen.view.topAnchor.constraint(equalTo: view.topAnchor), screen.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                screen.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), screen.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        showScreen()
    }

    private func showScreen() {
        guard isViewLoaded else { return }
        project.view.isHidden = shown.isScreen
        reviews.view.isHidden = shown != .reviews
        issues.view.isHidden = shown != .issues
    }
}

/// One of the screens, and beside it the chat, which is the same for all of them.
final class MainSplitViewController: NSSplitViewController {
    static let defaultSideWidth: CGFloat = 480
    /// The second one still fits in the smallest window, beside the narrowest chat.
    private static let narrowest: (project: CGFloat, screen: CGFloat) = (300, 560)

    let project: ProjectSplitViewController
    let screens: ScreensViewController
    var changesItem: NSSplitViewItem { project.changesItem }
    private let mainItem: NSSplitViewItem
    let sideItem: NSSplitViewItem
    private let store: WindowLayoutStore
    var onCollapse: () -> Void = {}
    private var persists = false
    /// Hidden beside the project, and open only as long as another screen is shown.
    private(set) var hidesSideInProject = false
    private var observation: NSKeyValueObservation?

    init(project: ProjectSplitViewController, reviews: NSViewController, issues: NSViewController, side: NSViewController, store: WindowLayoutStore) {
        self.project = project
        self.store = store
        screens = ScreensViewController(project: project, reviews: reviews, issues: issues)
        sideItem = NSSplitViewItem(viewController: side)
        mainItem = NSSplitViewItem(viewController: screens)
        super.init(nibName: nil, bundle: nil)

        splitView = IslandSplitView()
        mainItem.minimumThickness = Self.narrowest.project
        mainItem.canCollapse = false
        sideItem.minimumThickness = 280
        sideItem.canCollapse = true
        sideItem.holdingPriority = NSLayoutConstraint.Priority(260)
        addSplitViewItem(mainItem)
        addSplitViewItem(sideItem)
        splitView.isVertical = true

        project.onCollapse = { [weak self] in self?.onCollapse() }
        observation = sideItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.saveCollapsed() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Call once the view has its final size; afterwards changes are saved.
    func restoreLayout() {
        splitView.setPosition(splitView.bounds.width - (store.sideWidth ?? Self.defaultSideWidth) - splitView.dividerThickness, ofDividerAt: 0)
        splitView.layoutSubtreeIfNeeded()
        project.restoreLayout()
        sideItem.isCollapsed = store.sideCollapsed
        persists = true
    }

    /// `keepsSide`: the chat is in use, and stays also where it was hidden before.
    func show(_ content: SidebarViewController.Content, keepsSide: Bool) {
        let was = screens.shown
        if content.isScreen, !was.isScreen { hidesSideInProject = sideItem.isCollapsed }
        screens.shown = content
        mainItem.minimumThickness = content.isScreen ? Self.narrowest.screen : Self.narrowest.project
        if content.isScreen, !was.isScreen { sideItem.isCollapsed = false }
        if !content.isScreen, was.isScreen {
            sideItem.isCollapsed = hidesSideInProject && !keepsSide
            saveCollapsed()
        }
    }

    func toggle(_ item: NSSplitViewItem) {
        item.animator().isCollapsed = !item.isCollapsed
    }

    private func saveCollapsed() {
        onCollapse()
        if persists, !screens.shown.isScreen { store.sideCollapsed = sideItem.isCollapsed }
    }

    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect,
                            ofDividerAt dividerIndex: Int) -> NSRect {
        splitView.grabArea(of: drawnRect)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        let side = sideItem.viewController.view.frame.width
        if persists, !sideItem.isCollapsed, side >= sideItem.minimumThickness { store.sideWidth = side }
    }
}

extension NSSplitView {
    /// Points on each side of a thin divider that also start a drag: one point alone is hard to hit.
    static let grabMargin: CGFloat = 5
    /// What can be grabbed is as wide where there is a gap.
    private var margin: CGFloat { dividerThickness > 1 ? 3 : Self.grabMargin }

    /// The drawn divider, wider where it can be grabbed.
    func grabArea(of drawn: NSRect) -> NSRect {
        isVertical ? drawn.insetBy(dx: -margin, dy: 0) : drawn.insetBy(dx: 0, dy: -margin)
    }
}

extension DiffMode {
    var title: String {
        switch self {
        case .unified: "Unified"
        case .split: "Split"
        case .full: "Full File"
        }
    }
}

/// The icon strip, which is always there, and next to it the panes.
final class WindowContentViewController: NSViewController {
    private let strip: IconStrip
    private let split: NSViewController
    private let color: NSColor

    /// `color`: the project's.
    init(strip: IconStrip, split: NSViewController, color: NSColor) {
        self.color = color
        self.strip = strip
        self.split = split
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = FrameView(color: color)
        addChild(split)
        for child in [strip, split.view] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            strip.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.view.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            split.view.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Island.gap),
            split.view.leadingAnchor.constraint(equalTo: strip.trailingAnchor),
            split.view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Island.gap),
        ])
        view = root
    }
}

/// A window that leaves Option-Up and Option-Down to the terminal while it has the focus: `claude` and shells use them, and the menu would take them.
final class ProjectWindow: NSWindow {
    var keepsOptionArrows: () -> Bool = { false }
    /// Returns whether it took the event.
    var beforeEvent: (NSEvent) -> Bool = { _ in false }

    override func sendEvent(_ event: NSEvent) {
        if [.keyDown, .flagsChanged].contains(event.type), beforeEvent(event) { return }
        // Such as F1, which a terminal would take, or Option-1, for which a text field would type "\u{00A1}".
        if event.type == .keyDown, Shortcuts.shared.takesFirst(event), NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Control-Tab would walk through the fields of the window.
        if event.type == .keyDown, event.keyCode == 48, event.modifierFlags.contains(.control), beforeEvent(event) { return true }
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if event.type == .keyDown, flags == .option, event.keyCode == 125 || event.keyCode == 126, keepsOptionArrows() {
            firstResponder?.keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class ProjectWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let folder: URL
    var onClose: ((ProjectWindowController) -> Void)?
    /// Called when a key would go past the first or last change or file.
    var onBoundary: () -> Void = { NSSound.beep() }
    /// Beside the code, and beside a pull request.
    /// The chats, beside the project as well as beside the pull requests and the issues.
    let rightPane: RightPaneViewController
    let split: MainSplitViewController
    let reviewScreen: ReviewScreen
    let issueScreen: IssueScreen
    let model: ProjectModel
    let sidebar: SidebarViewController
    var changes: ChangesViewController { sidebar.changes }
    let strip = IconStrip()
    let runner: ScriptRunner
    let panel: BottomPanelViewController
    let codeArea: CodeAreaViewController
    let code: CodeViewController
    let fileTabs: FileTabsViewController
    var modeControl: ModeControl { fileTabs.modes }
    let searchPanel: SearchPanel
    let finder: FileFinder
    let projectButton = HeaderButton(icon: .letters, label: "Project", weight: .medium)
    let branchButton = HeaderButton(icon: .symbol("arrow.triangle.branch"), label: "Git branch", widest: nil)
    /// That the name of the branch has the number of.
    let issueButton = HeaderButton(icon: .symbol("checklist"), label: "Issue of the branch", hasArrow: false)
    let scriptButton = HeaderButton(label: "Script", weight: .medium)
    let nodeButton = HeaderButton(icon: .file("server.js"), label: "Node.js version")
    let runButton = ActionButton(), stopButton = ActionButton()
    /// The window got the keyboard.
    var onKey: () -> Void = {}
    var dropdown: DropdownPanel?
    var accountPanel: AccountPanel?
    /// Those of the branch dropdown that were opened or closed by hand.
    var openBranchFolders: [String: Bool] = [:]
    var installQuestion: NSAlert?
    /// Those that are not done.
    var installs: Set<ScriptID> = []
    /// What the panel was like before them.
    var panelBeforeInstalls: (isShown: Bool, tab: NSViewController?)?
    /// See `note`.
    var gitNote: String?
    var gitNoteTask: Task<Void, Never>?
    /// Asks the remote what is new without being told to. Off in tests.
    var fetchesQuietly = false
    var newsHead: GitHead?
    /// Looks for who wrote the line that was clicked.
    var authorTask: Task<Void, Never>?
    var stickyTask: Task<Void, Never>?
    /// What the names behind the lines at the top are about.
    var stickySource: (id: String, text: TextLines)?
    var revealInFinder: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    var popUpMenu: (NSMenu, NSPoint, NSView) -> Void = { $0.popUp(positioning: nil, at: $1, in: $2) }
    /// The list that the project dropdown shows; opening and choosing a folder are the application's work.
    var recent: RecentProjects?
    var onOpenProject: (URL) -> Void = { _ in }
    var onOpenFolder: () -> Void = {}
    private static let projectItem = NSToolbarItem.Identifier("VibeDiff.project")
    static let branchItem = NSToolbarItem.Identifier("VibeDiff.branch")
    static let issueItem = NSToolbarItem.Identifier("VibeDiff.issue")
    static let scriptItem = NSToolbarItem.Identifier("VibeDiff.script")
    static let nodeItem = NSToolbarItem.Identifier("VibeDiff.node")
    static let runItem = NSToolbarItem.Identifier("VibeDiff.run")
    static let helpItem = NSToolbarItem.Identifier("VibeDiff.help")
    private(set) lazy var helpButton = ActionButton("questionmark.circle", "Tutorial", target: self, action: #selector(helpClicked(_:)))
    var onHelp: () -> Void = {}
    @objc private func helpClicked(_ sender: Any?) { onHelp() }
    static let settingsItem = NSToolbarItem.Identifier("VibeDiff.settings")
    private(set) lazy var settingsButton = ActionButton("gearshape", "Project Settings", target: self, action: #selector(showProjectSettings(_:)))
    static let stopItem = NSToolbarItem.Identifier("VibeDiff.stop")
    let store: WindowLayoutStore
    let project: ProjectStore
    let accounts: ClaudeAccounts
    /// Finds `claude` as the shell has it, without an account of ours.
    let launcher: ClaudeLaunch.Launcher
    let monitor: AccountMonitor
    var accountObservers: [NSObjectProtocol] = []
    /// That of the service where the project's remotes are; one that asks nothing until those were read.
    var reviews = ReviewMonitor()
    let reviewMonitors: ReviewMonitors
    var reviewObserver: NSObjectProtocol?
    let linear: LinearMonitor
    var linearObserver: NSObjectProtocol?
    var repositoryTask: Task<Void, Never>?
    var isFindingSource = false
    var wasListShown = false
    /// Accounts whose login was read for this window's chats.
    var loginsRead: Set<String> = []
    var trail = CodeTrail()
    var linkTask: Task<Void, Never>?
    var linkHint: NSPopover?
    var threadPopover: NSPopover?
    /// The history of a file or of lines.
    var historyPanel: PopupPanel?
    var commitPanel: PopupPanel?
    private var hasOpenedFiles = false
    let switcher = FileSwitcher()
    /// What the popover is about.
    var openSpot: ReviewMonitor.LineDraft?
    private var persistsFrame = false

    /// The chat and the terminal that are shown, or were last.
    var chat: ClaudeTab { rightPane.current }
    var terminal: TerminalViewController { panel.terminal }
    var hasRunningCommand: Bool { panel.hasRunningCommand }

    /// `chat`: nil finds the real `claude` as the login shell has it.
    init(folder: URL, startupCommand: String? = nil, chat launcher: ClaudeLaunch.Launcher? = nil,
         storage: KeyValueStorage = UserDefaults.standard, monitor: AccountMonitor = AccountMonitor(), reviews: ReviewMonitors = ReviewMonitors(),
         linear: LinearMonitor = LinearMonitor()) {
        self.monitor = monitor
        self.linear = linear
        reviewMonitors = reviews
        self.folder = folder
        store = WindowLayoutStore(storage: storage)
        let model = ProjectModel(folder: folder)
        self.model = model
        let launcher = launcher ?? ClaudeLaunch.live(folder: folder)
        self.launcher = launcher
        let project = ProjectStore(storage: storage, path: RecentProjects.path(folder)), accounts = ClaudeAccounts(storage: storage)
        self.project = project
        // Changes never lists files that git does not know.
        model.showsUnversioned = false
        self.accounts = accounts
        rightPane = RightPaneViewController { given in ClaudeTab(account: given ?? accounts.chosen(for: project), launcher: launcher) }
        searchPanel = SearchPanel { [weak model] text, options, limit in try await model?.search(text, options: options, limit: limit) ?? [] }
        finder = FileFinder { [weak model] in
            guard let model else { throw CancellationError() }
            return try await model.allFiles()
        }
        runner = ScriptRunner(model: model, store: project)
        sidebar = SidebarViewController(model: model, runner: runner, store: store, project: project, reviews: self.reviews, linear: linear)
        code = CodeViewController(model: model, mode: store.editorMode)
        fileTabs = FileTabsViewController(model: model, code: code)
        var command = startupCommand
        panel = BottomPanelViewController(runner: runner) { given in
            defer { command = nil }
            return TerminalViewController(folder: folder, startupCommand: given ?? command) { accounts.chosen(for: project) }
        }
        codeArea = CodeAreaViewController(code: fileTabs, panel: panel, store: store)
        reviewScreen = ReviewScreen(list: sidebar.reviews, store: store)
        issueScreen = IssueScreen(list: sidebar.issues, store: store)
        split = MainSplitViewController(project: ProjectSplitViewController(changes: sidebar, code: codeArea, store: store), reviews: reviewScreen, issues: issueScreen, side: rightPane, store: store)

        let window = ProjectWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 900, height: 500)
        window.title = folder.lastPathComponent
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.frame
        for pane in [fileTabs, panel, rightPane] as [NSViewController] { pane.view.becomeIsland() }
        window.contentViewController = WindowContentViewController(strip: strip, split: split, color: ProjectBadge.nsColor(folder.lastPathComponent))
        modeControl.onChoose = { [weak self] in self?.setMode($0) }
        code.onChooseMode = { [weak self] in self?.setMode($0) }
        code.opensChanges = store.opensChanges
        code.onOpensChanges = { [weak self] in self?.store.opensChanges = $0 }
        showMode()
        setUpSearch()
        setUpTabs()
        setUpUsages()
        setUpLinks()
        setUpHistory()
        setUpFiles()
        setUpHeader()
        setUpScripts()
        setUpNode()
        setUpAccounts()
        setUpReviews()
        setUpIssues()
        let toolbar = NSToolbar(identifier: "VibeDiff.main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unifiedCompact
        // The project button shows it; the title itself stays for the Window menu and Mission Control.
        window.titleVisibility = .hidden
        window.toolbar = toolbar
        // Hides the items that have nothing to show.
        showScripts()
        if let saved = project.windowFrame ?? store.windowFrame {
            let frame = NSScreen.main.map { window.constrainFrameRect(saved, to: $0) } ?? saved
            window.setFrame(frame, display: false)
        } else {
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.center()
        }
        // Not told by the delegate, which is set later.
        fitBranch()
        window.contentView?.layoutSubtreeIfNeeded()
        split.restoreLayout()
        window.contentView?.layoutSubtreeIfNeeded()
        rightPane.startShown()
        window.delegate = self
        window.beforeEvent = { [weak self] in self?.handleSwitcher($0) ?? false }
        window.keepsOptionArrows = { [weak self] in self?.panel.hasFocus ?? false }
        persistsFrame = true
        split.onCollapse = { [weak self] in self?.showSidebar() }
        showSidebar()
        if store.showsTerminal { placePanel(withTerminal: true) }
        fileTabs.onFiles = { project.openFiles = $0 }
        model.onUpdate = { [weak self] in
            self?.openFilesAgain()
            self?.fileTabs.update()
            self?.sidebar.update()
            self?.showSidebar()
            self?.code.update()
            self?.showLineComments()
            self?.findReviewSource()
            // Opening a search result shows full file mode for a while.
            self?.showMode()
            self?.showBranch()
            self?.showBranchIssue()
            self?.lookForNews()
            self?.showScripts()
        }
        model.start()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The tabs that were open when the window was closed, once the repository can be read.
    private func openFilesAgain() {
        guard !hasOpenedFiles, model.hasList, let root = model.root else { return }
        hasOpenedFiles = true
        let saved = project.openFiles
        fileTabs.open(OpenFiles(paths: saved.paths.filter { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }, shown: saved.shown))
    }

    /// Opens at the saved size, shifted from a window that is already open.
    func cascade(from other: NSWindow) {
        guard let window else { return }
        window.setFrameTopLeftPoint(NSPoint(x: other.frame.minX + 24, y: other.frame.maxY - 24))
        if let screen = other.screen ?? NSScreen.main {
            window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
        }
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if split.sideItem.isCollapsed { code.focus() } else { rightPane.focus() }
    }

    @objc func toggleChanges(_ sender: Any?) {
        showProject()
        split.toggle(split.changesItem)
    }

    @objc func toggleSidePane(_ sender: Any?) {
        let hadFocus = rightPane.hasFocus
        split.toggle(split.sideItem)
        if !split.sideItem.isCollapsed {
            rightPane.startShown()
            rightPane.focus()
        } else if hadFocus {
            focusScreen()
        }
    }

    @objc func showChanges(_ sender: Any?) { showSidebar(.changes) }
    /// Below the list that is shown.
    @objc func showScriptList(_ sender: Any?) {
        showProject()
        if split.changesItem.isCollapsed { split.changesItem.isCollapsed = false }
        sidebar.showsScripts = true
        showSidebar()
        sidebar.scripts.focus()
    }

    @objc func showCode(_ sender: Any?) {
        showProject()
        code.focus()
    }

    @objc func showSidePane(_ sender: Any?) {
        if split.sideItem.isCollapsed {
            split.sideItem.isCollapsed = false
            rightPane.startShown()
        }
        rightPane.focus()
    }

    /// In the shown chat while it has not started, else in a new tab.
    @objc func continueLastConversation(_ sender: Any?) {
        rightPane.continueLast()
        showSidePane(sender)
    }

    @objc func newChat(_ sender: Any?) {
        // Behind a hidden pane there may be one that was never started; before the pane opens, or that one starts as well.
        if !split.sideItem.isCollapsed || chat.hasStarted { rightPane.newChat() }
        showSidePane(sender)
    }

    @objc func chooseMode(_ sender: NSMenuItem) {
        let mode = DiffMode.allCases[sender.tag]
        if isReviewing { reviewScreen.review?.shownDiff?.modes.onChoose(mode) } else { setMode(mode) }
    }

    private func setMode(_ mode: DiffMode) {
        code.mode = mode
        store.editorMode = mode
        if mode != .full { store.diffMode = mode }
        showMode()
    }

    private func showMode() {
        if modeControl.selected != code.mode { modeControl.selected = code.mode }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.projectItem, Self.branchItem, Self.issueItem, .flexibleSpace,
         Self.nodeItem, Self.scriptItem, Self.runItem, Self.stopItem, Self.settingsItem, Self.helpItem]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        switch identifier {
        case Self.projectItem:
            item.label = "Project"
            item.view = projectButton
            item.isNavigational = true
            item.visibilityPriority = .high
        case Self.branchItem:
            item.label = "Branch"
            item.view = branchButton
            item.isNavigational = true
            item.visibilityPriority = .high
        case Self.issueItem:
            item.label = "Issue"
            item.view = issueButton
            item.isNavigational = true
        case Self.scriptItem:
            item.label = "Script"
            item.view = scriptButton
        case Self.nodeItem:
            item.label = "Node.js"
            item.view = nodeButton
            // It is in the Run menu too.
            item.visibilityPriority = .low
        case Self.runItem:
            item.label = "Run"
            item.view = runButton
            item.visibilityPriority = .high
        case Self.helpItem:
            item.label = "Tutorial"
            item.view = helpButton
        case Self.settingsItem:
            item.label = "Project Settings"
            item.view = settingsButton
        case Self.stopItem:
            item.label = "Stop"
            item.view = stopButton
            item.visibilityPriority = .high
        default: return nil
        }
        // They draw themselves, without the system's capsule around them.
        if item.view is QuietButton { item.isBordered = false }
        return item
    }

    @objc func nextChange(_ sender: Any?) { stepChange(.next) }
    @objc func previousChange(_ sender: Any?) { stepChange(.previous) }
    @objc func nextFile(_ sender: Any?) { openFile(.next, arriving: nil) }
    @objc func previousFile(_ sender: Any?) { openFile(.previous, arriving: nil) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // These are about code, and a pull request or an issue covers it.
        if isOnIssues, let action = item.action, Self.codeActions.contains(action) { return false }
        if isReviewing, let action = item.action, Self.codeActions.contains(action) { return validateInReview(item, action) }
        switch item.action {
        case #selector(nextChange(_:)), #selector(previousChange(_:)), #selector(nextFile(_:)), #selector(previousFile(_:)):
            // Under the search panel the arrows belong to its results, and the file behind it must not change.
            return !model.files.isEmpty && !isSearching
        case #selector(goBack(_:)): return trail.canGoBack && !isSearching
        case #selector(goForward(_:)): return trail.canGoForward && !isSearching
        case #selector(sendSelectionToClaude(_:)): return code.codeView.selectedCode != nil && window?.attachedSheet == nil
        case #selector(addFileToClaude(_:)): return canAddFileToClaude
        case #selector(collapseBlock(_:)), #selector(expandBlock(_:)), #selector(collapseAllBlocks(_:)): return code.canCollapse
        case #selector(expandAllBlocks(_:)): return code.hasCollapsed
        case #selector(toggleGitLog(_:)): return model.head != nil
        case #selector(showIssues(_:)): return showsIssues
        case #selector(showProjectSettings(_:)): return window?.attachedSheet == nil
        case #selector(showFileHistory(_:)): return model.selection != nil
        case #selector(copyFilePath(_:)): return model.root != nil
        case #selector(showSelectionHistory(_:)): return code.codeView.selectedCode != nil
        case #selector(toggleScriptList(_:)): return model.hasScripts
        case #selector(chooseNode(_:)): return !model.packages.isEmpty
        case #selector(toggleInstallQuestion(_:)):
            item.state = store.asksToInstall ? .on : .off
            return true
        case #selector(runScript(_:)):
            item.title = runner.chosen.map { "\(runner.isActive($0) ? "Restart" : "Run") \u{201C}\(runner.title($0))\u{201D}" } ?? "Run Script"
            return runner.chosen != nil
        case #selector(chooseScript(_:)): return runner.chosen != nil
        case #selector(stopScript(_:)): return runner.chosen.map(runner.isActive) ?? false
        case #selector(togglePanel(_:)): return !panel.tabs.isEmpty
        // Under a question the tab it is about must stay.
        case #selector(closeTab(_:)), #selector(goToFile(_:)), #selector(newTab(_:)): return window?.attachedSheet == nil
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return window?.attachedSheet == nil && tabCount > 1 && !isSearching
        case #selector(switchBranch(_:)): return model.head != nil && canRunGit
        case #selector(showStashes(_:)): return model.head != nil && canRunGit
        case #selector(showSubmodules(_:)), #selector(updateSubmodules(_:)): return hasSubmodules && canRunGit
        case #selector(newBranch(_:)), #selector(stashChanges(_:)), #selector(undoCommit(_:)), #selector(fetchRemotes(_:)), #selector(openCommit(_:)), #selector(revertFile(_:)), #selector(revertFiles(_:)), #selector(addSelectedFiles(_:)): return model.head != nil && canRunGit && model.operation == nil
        case #selector(pushBranch(_:)), #selector(pull(_:)):
            guard case .branch? = model.head else { return false }
            return canRunGit && model.operation == nil
        case #selector(continueGitOperation(_:)), #selector(abortGitOperation(_:)):
            let isContinue = item.action == #selector(continueGitOperation(_:)), noun = model.operation?.noun ?? "Merge"
            item.title = isContinue ? "Continue \(noun)" : "Abort \(noun)\u{2026}"
            return model.operation != nil && canRunGit
        case #selector(chooseMode(_:)):
            item.state = DiffMode.allCases[item.tag] == code.mode ? .on : .off
            return true
        default: return validateSearchItem(item)
        }
    }

    /// Beside its files there is code as well.
    private func validateInReview(_ item: NSMenuItem, _ action: Selector) -> Bool {
        guard let diff = reviewScreen.review?.shownDiff else { return false }
        switch action {
        case #selector(nextChange(_:)), #selector(previousChange(_:)): return !isSearching
        case #selector(sendSelectionToClaude(_:)), #selector(addFileToClaude(_:)): return diff.preview.code.codeView.selectedCode != nil
        case #selector(showFindBar(_:)): return true
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return diff.preview.code.canRepeatFind
        case #selector(chooseMode(_:)):
            item.state = DiffMode.allCases[item.tag] == diff.preview.code.mode ? .on : .off
            return true
        default: return false
        }
    }

    private static let codeActions: Set<Selector> = [
        #selector(nextChange(_:)), #selector(previousChange(_:)), #selector(sendSelectionToClaude(_:)), #selector(addFileToClaude(_:)), #selector(collapseBlock(_:)), #selector(expandBlock(_:)),
        #selector(collapseAllBlocks(_:)), #selector(expandAllBlocks(_:)), #selector(showFileHistory(_:)), #selector(showSelectionHistory(_:)),
        #selector(showFindBar(_:)), #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)), #selector(chooseMode(_:)),
    ]

    private var isSearching: Bool { searchPanel.isOpen || finder.isOpen }

    /// Not while one runs or a question about one is open.
    private var canRunGit: Bool { model.activity == nil && window?.attachedSheet == nil }

    private var isLoadingFile: Bool {
        code.isPreparing || (model.selection != nil && model.loaded == nil && model.selectionFailure == nil)
    }

    private func stepChange(_ direction: ChangeNavigation.Direction) {
        if !isInProject { return reviewScreen.review?.shownDiff?.step(direction) ?? () }
        if isLoadingFile { return }
        if code.step(direction) { return }
        openFile(direction, arriving: direction == .next ? .first : .last)
    }

    /// Selects the neighbouring file; `arriving` says which of its changes to land on once the diff has loaded.
    private func openFile(_ direction: ChangeNavigation.Direction, arriving: CodeViewController.Arrival?) {
        let files = model.files
        let current = model.selection.flatMap { selected in files.firstIndex { $0.path == selected.path } }
        guard let index = ChangeNavigation.fileStep(from: current, count: files.count, direction: direction) else {
            onBoundary()
            return
        }
        if let arriving { code.expectArrival(at: arriving, in: files[index]) }
        model.selection = files[index]
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.retryIfNotOpened()
        lookForNews(isBack: true)
        onKey()
    }
    func windowDidResignKey(_ notification: Notification) {
        switcher.close()
        model.saveText()
    }
    func windowDidResize(_ notification: Notification) {
        fitBranch()
        saveFrame()
    }

    /// The branch is named in full, unless the other buttons would leave the window for it.
    func fitBranch() { if let width = window?.frame.width { branchButton.widestName = max(130, width - 560) } }
    func windowDidMove(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard persistsFrame, let frame = window?.frame else { return }
        store.windowFrame = frame
        project.windowFrame = frame
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard panel.hasRunningCommand || runner.isRunning else { return true }
        guard sender.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = "Close this window?"
        alert.informativeText = panel.hasRunningCommand ? "A command is still running in the terminal. Closing the window stops it."
            : "A script is still running. Closing the window stops it."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { response in
            if response == .alertFirstButtonReturn { sender.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        isClosing = true
        for floating in [finder, searchPanel] as [FloatingPanel] { floating.close(restoringFocus: false) }
        dropdown?.close()
        accountPanel?.close()
        gitNoteTask?.cancel()
        authorTask?.cancel()
        stickyTask?.cancel()
        accountObservers.forEach(NotificationCenter.default.removeObserver)
        historyPanel?.close()
        commitPanel?.close()
        reviewScreen.review?.closeDiff()
        switcher.close()
        threadPopover?.close()
        linkTask?.cancel()
        repositoryTask?.cancel()
        reviewObserver.map(NotificationCenter.default.removeObserver)
        reviews.forget(self)
        linearObserver.map(NotificationCenter.default.removeObserver)
        linear.forget(self)
        model.stop()
        ProcessTeardown.finishLater(shutdown())
        window?.delegate = nil
        window?.contentViewController = nil
        onClose?(self)
        onClose = nil
    }

    private(set) var isClosing = false

    /// Ends the shells, the scripts and every Claude Code, without closing the window; the caller finishes them.
    func shutdown() -> [ProcessTeardown] {
        isClosing = true
        model.saveText()
        return panel.shutdown() + runner.shutdown() + rightPane.shutdown()
    }
}
