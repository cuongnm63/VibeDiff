import AppKit
import VibeDiffCore

/// The left pane: one of its lists, chosen with the icons of `IconStrip`, and the npm scripts below it.
final class SidebarViewController: NSViewController, NSSplitViewDelegate {
    enum Content: String, CaseIterable {
        case files, changes, reviews, issues

        /// It has one of its own (`ListScreen`), without anything of the project.
        var isScreen: Bool { self == .reviews || self == .issues }

        var title: String {
            switch self {
            case .files: "Files"
            case .changes: "Changes"
            case .reviews: "Pull Requests"
            case .issues: "Issues"
            }
        }

        /// In the Navigate menu, which has its shortcut.
        var action: Selector {
            switch self {
            case .files: #selector(ProjectWindowController.showFiles(_:))
            case .changes: #selector(ProjectWindowController.showChanges(_:))
            case .reviews: #selector(ProjectWindowController.showReviews(_:))
            case .issues: #selector(ProjectWindowController.showIssues(_:))
            }
        }

        var image: NSImage {
            switch self {
            case .files: Self.symbol("folder")
            case .changes: Self.symbol("plus.forwardslash.minus")
            case .reviews: ReviewLook.mark(.gitHub)
            case .issues: Self.symbol("checklist")
            }
        }

        private static func symbol(_ name: String) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: nil)! }
    }

    let changes: ChangesViewController
    let files: FilesViewController
    let scripts: ScriptsViewController
    let reviews: ReviewsViewController
    let issues: IssuesViewController
    private let model: ProjectModel
    private let store: WindowLayoutStore
    private(set) var content: Content
    /// Before the pull requests or the issues.
    private(set) var previous = Content.changes
    /// Whether the pane is open: the list of all files is read only while it can be seen.
    var isOpen = true { didSet { if isOpen != oldValue { readFiles() } } }
    private let panes = IslandSplitView()
    let lists = NSView()
    /// The scripts were just added and have no height yet.
    private var needsHeight = false
    /// Whether the scripts are wanted; without any there is nothing to show.
    var showsScripts: Bool {
        didSet {
            guard showsScripts != oldValue else { return }
            store.showsScripts = showsScripts
            placeScripts()
        }
    }
    var areScriptsShown: Bool { showsScripts && model.hasScripts }

    init(model: ProjectModel, runner: ScriptRunner, store: WindowLayoutStore, project: ProjectStore, reviews monitor: ReviewMonitor, linear: LinearMonitor) {
        self.model = model
        self.store = store
        changes = ChangesViewController(model: model, store: store)
        files = FilesViewController(model: model, store: project)
        scripts = ScriptsViewController(model: model, runner: runner)
        reviews = ReviewsViewController(monitor: monitor)
        issues = IssuesViewController(monitor: linear)
        // It is the same for all projects, and this one may have no issues.
        content = store.sidebar == .issues && !project.linear.isShown ? .changes : store.sidebar
        showsScripts = store.showsScripts
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        panes.isVertical = false
        panes.delegate = self
        lists.becomeIsland()
        scripts.view.becomeIsland()
        panes.addArrangedSubview(lists)
        view = panes
        place()
        placeScripts()
    }

    private func controller(_ content: Content) -> any NSViewController & SidebarList {
        switch content {
        case .files: files
        case .changes: changes
        case .reviews: reviews
        case .issues: issues
        }
    }

    var shown: Content { content }

    func show(_ content: Content) {
        if !self.content.isScreen { previous = self.content }
        self.content = content
        store.sidebar = content
        place()
    }

    func update() {
        place()
        placeScripts()
        controller(shown).update()
    }

    // MARK: The scripts

    private func placeScripts() {
        guard isViewLoaded, areScriptsShown != (scripts.parent != nil) else { return }
        if areScriptsShown {
            addChild(scripts)
            panes.addArrangedSubview(scripts.view)
            scripts.update()
            needsHeight = true
            view.needsLayout = true
        } else {
            let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: scripts.view) == true
            panes.removeArrangedSubview(scripts.view)
            drop(scripts)
            if hadFocus { focus() }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard needsHeight, panes.bounds.height > 0 else { return }
        needsHeight = false
        panes.setPosition((panes.bounds.height * (1 - store.scriptsShare)).rounded(), ofDividerAt: 0)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { 100 }
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        splitView.grabArea(of: drawnRect)
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { splitView.bounds.height - 80 }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Only a drag of the divider is a choice.
        guard areScriptsShown, !needsHeight, NSApp.currentEvent?.type == .leftMouseDragged, panes.bounds.height > 0 else { return }
        store.scriptsShare = scripts.view.frame.height / panes.bounds.height
    }

    func focus() { controller(shown).focus() }

    private func place() {
        guard isViewLoaded else { return }
        readFiles()
        guard !shown.isScreen else { return }
        let wanted = controller(shown)
        guard wanted.parent == nil || wanted.view.isHidden else { return }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: lists) == true
        if wanted.parent == nil {
            addChild(wanted)
            let child = wanted.view
            child.translatesAutoresizingMaskIntoConstraints = false
            lists.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: lists.topAnchor),
                child.bottomAnchor.constraint(equalTo: lists.bottomAnchor),
                child.leadingAnchor.constraint(equalTo: lists.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: lists.trailingAnchor),
            ])
        }
        wanted.view.isHidden = false
        wanted.update()
        if hadFocus { wanted.focus() }
        for other in children where other !== wanted && other !== scripts { other.view.isHidden = true }
    }

    private func readFiles() {
        let wanted = isOpen && shown == .files
        guard model.showsAllFiles != wanted else { return }
        model.showsAllFiles = wanted
        if !wanted { files.update() }
    }
}

/// The icons at the left edge of the window.
final class IconStrip: NSView {
    static let width: CGFloat = 40
    private static let gap: CGFloat = 10
    private(set) var buttons: [SidebarViewController.Content: NSButton] = [:]
    var onChoose: (SidebarViewController.Content) -> Void = { _ in }
    /// At the bottom, next to the panel it opens.
    let terminalButton: NSButton = StripButton(image: NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: "Terminal")!, target: nil, action: nil)
    var onTerminal: () -> Void = {}
    let gitButton: NSButton = StripButton(image: NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Git Log")!, target: nil, action: nil)
    var onGit: () -> Void = {}
    /// Above those two, as what it opens is at the bottom as well.
    let scriptsButton: NSButton = StripButton(image: NSImage(systemSymbolName: "shippingbox", accessibilityDescription: "Scripts")!, target: nil, action: nil)
    var onScripts: () -> Void = {}
    private static let scriptsTitle = "Scripts"
    let badge: NSImageView = BadgeView()
    let reviewBadge: NSImageView = BadgeView()
    private(set) var waiting = 0
    private(set) var service = ReviewService.gitHub
    private(set) var running = 0

    init() {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = Self.gap
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, content) in SidebarViewController.Content.allCases.enumerated() {
            let button = StripButton(image: content.image,
                                     target: self, action: #selector(clicked(_:)))
            button.tag = index
            Shortcuts.shared.tip(button, content.title, content.action)
            button.setAccessibilityLabel(content.title)
            buttons[content] = button
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        terminalButton.target = self
        terminalButton.action = #selector(terminalClicked(_:))
        Shortcuts.shared.tip(terminalButton, "Terminal", #selector(ProjectWindowController.toggleTerminal(_:)))
        terminalButton.setAccessibilityLabel("Terminal")
        gitButton.target = self
        gitButton.action = #selector(gitClicked(_:))
        Shortcuts.shared.tip(gitButton, "Git Log", #selector(ProjectWindowController.toggleGitLog(_:)))
        gitButton.setAccessibilityLabel("Git Log")
        scriptsButton.target = self
        scriptsButton.action = #selector(scriptsClicked(_:))
        Shortcuts.shared.tip(scriptsButton, Self.scriptsTitle, #selector(ProjectWindowController.toggleScriptList(_:)))
        scriptsButton.setAccessibilityLabel(Self.scriptsTitle)
        for badge in [badge, reviewBadge] {
            badge.isHidden = true
            badge.unregisterDraggedTypes()
        }
        for view in [terminalButton, gitButton, scriptsButton, badge, reviewBadge] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let scripts = scriptsButton, reviews = buttons[.reviews]!
        NSLayoutConstraint.activate([
            terminalButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            terminalButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            gitButton.bottomAnchor.constraint(equalTo: terminalButton.topAnchor, constant: -Self.gap),
            gitButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            scripts.bottomAnchor.constraint(equalTo: gitButton.topAnchor, constant: -Self.gap),
            scripts.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.trailingAnchor.constraint(equalTo: scripts.trailingAnchor, constant: 3),
            badge.topAnchor.constraint(equalTo: scripts.topAnchor, constant: -2),
            reviewBadge.trailingAnchor.constraint(equalTo: reviews.trailingAnchor, constant: 3),
            reviewBadge.topAnchor.constraint(equalTo: reviews.topAnchor, constant: -2),
            widthAnchor.constraint(equalToConstant: Self.width),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `shown` is nil while the pane is hidden.
    func show(_ shown: SidebarViewController.Content?, hasScripts: Bool, showsScripts: Bool) {
        for (content, button) in buttons { button.state = content == shown ? .on : .off }
        scriptsButton.state = showsScripts ? .on : .off
        if scriptsButton.isHidden == hasScripts { scriptsButton.isHidden = !hasScripts }
        showBadge()
    }

    func showIssues(_ isShown: Bool) { buttons[.issues]?.isHidden = !isShown }
    func showTerminal(_ isShown: Bool) { terminalButton.state = isShown ? .on : .off }
    func showGit(_ isShown: Bool) { gitButton.state = isShown ? .on : .off }

    /// How many scripts run, on their icon.
    func showRunning(_ count: Int) {
        guard count != running else { return }
        running = count
        badge.image = count > 0 ? CountBadge.image(count) : nil
        showBadge()
        let title = Self.scriptsTitle
        Shortcuts.shared.tip(scriptsButton, count > 0 ? "\(title): \(count) running" : title, #selector(ProjectWindowController.toggleScriptList(_:)))
        scriptsButton.setAccessibilityLabel(count > 0 ? "\(title), \(count) running" : title)
    }

    /// How many pull requests wait for the user, on their icon.
    func showWaiting(_ count: Int) {
        guard count != waiting else { return }
        waiting = count
        reviewBadge.image = count > 0 ? CountBadge.image(count, color: NSColor(srgbRed: 0.79, green: 0.22, blue: 0.2, alpha: 1)) : nil
        reviewBadge.isHidden = count == 0
        describeReviews()
    }

    /// Where the project's pull requests are.
    func showService(_ new: ReviewService) {
        guard new != service else { return }
        service = new
        buttons[.reviews]?.image = ReviewLook.mark(new)
        describeReviews()
    }

    private func describeReviews() {
        let title = service.requests, count = waiting
        if let button = buttons[.reviews] { Shortcuts.shared.tip(button, count > 0 ? "\(title): \(count) waiting for your review" : title, #selector(ProjectWindowController.showReviews(_:))) }
        buttons[.reviews]?.setAccessibilityLabel(count > 0 ? "\(title), \(count) waiting for your review" : title)
    }

    private func showBadge() { badge.isHidden = running == 0 || scriptsButton.isHidden }

    @objc private func scriptsClicked(_ sender: NSButton) { onScripts() }
    @objc private func gitClicked(_ sender: NSButton) { onGit() }
    @objc private func terminalClicked(_ sender: NSButton) { onTerminal() }
    @objc private func clicked(_ sender: NSButton) { onChoose(SidebarViewController.Content.allCases[sender.tag]) }

}

/// Lets clicks through to the icon below it.
private final class BadgeView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A number in a capsule, green if nothing else is said.
enum CountBadge {
    static func image(_ count: Int, color: NSColor = NSColor(srgbRed: 0.12, green: 0.52, blue: 0.25, alpha: 1)) -> NSImage {
        let text = NSAttributedString(string: count > 99 ? "99+" : "\(count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white,
        ])
        let size = NSSize(width: max(16, text.size().width.rounded(.up) + 8), height: 16)
        return NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            let inner = text.size()
            text.draw(at: NSPoint(x: (rect.width - inner.width) / 2, y: (rect.height - inner.height) / 2))
            return true
        }
    }
}

private final class StripButton: QuietButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.momentaryChange)
        isBordered = false
        imagePosition = .imageOnly
        refusesFirstResponder = true
        symbolConfiguration = .init(pointSize: 15, weight: .regular)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 30), heightAnchor.constraint(equalToConstant: 30)])
    }

    convenience init(image: NSImage, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.image = image
        self.target = target
        self.action = action
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var state: NSControl.StateValue {
        didSet { contentTintColor = state == .on ? .labelColor : .secondaryLabelColor }
    }

    override func drawBackground() {
        guard state == .on else { return super.drawBackground() }
        Theme.stripSelection.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}
