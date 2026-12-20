import AppKit
import VibeDiffCore

/// The left pane: one of four lists, chosen with the icons of `IconStrip`.
final class SidebarViewController: NSViewController {
    enum Content: String, CaseIterable {
        case files, changes, scripts, reviews

        var title: String {
            switch self {
            case .files: "Files"
            case .changes: "Changes"
            case .scripts: "npm Scripts"
            case .reviews: "Pull Requests"
            }
        }

        /// The shortcut in the Navigate menu.
        var shortcut: String {
            switch self {
            case .files: "\u{2318}1"
            case .changes: "\u{2318}2"
            case .scripts: "\u{2318}3"
            case .reviews: "\u{2318}6"
            }
        }

        var image: NSImage {
            switch self {
            case .files: Self.symbol("folder")
            case .changes: Self.symbol("plus.forwardslash.minus")
            case .scripts: Self.symbol("shippingbox")
            case .reviews: ReviewLook.mark(.gitHub)
            }
        }

        private static func symbol(_ name: String) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: nil)! }
    }

    let changes: ChangesViewController
    let files: FilesViewController
    let scripts: ScriptsViewController
    let reviews: ReviewsViewController
    private let model: ProjectModel
    private let store: WindowLayoutStore
    private(set) var content: Content
    /// Whether the pane is open: the list of all files is read only while it can be seen.
    var isOpen = true { didSet { if isOpen != oldValue { readFiles() } } }

    init(model: ProjectModel, runner: ScriptRunner, store: WindowLayoutStore, project: ProjectStore, reviews monitor: ReviewMonitor) {
        self.model = model
        self.store = store
        changes = ChangesViewController(model: model)
        files = FilesViewController(model: model, store: project)
        scripts = ScriptsViewController(model: model, runner: runner)
        reviews = ReviewsViewController(monitor: monitor)
        content = store.sidebar
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = NSView()
        place()
    }

    private func controller(_ content: Content) -> any NSViewController & SidebarList {
        switch content {
        case .files: files
        case .changes: changes
        case .scripts: scripts
        case .reviews: reviews
        }
    }

    /// Without scripts the changes stand in for them; the choice is kept, as the scripts may only not be read yet.
    var shown: Content { content == .scripts && model.packages.isEmpty ? .changes : content }

    func show(_ content: Content) {
        self.content = content
        store.sidebar = content
        place()
    }

    func update() {
        place()
        controller(shown).update()
    }

    func focus() { controller(shown).focus() }

    private func place() {
        guard isViewLoaded else { return }
        readFiles()
        let wanted = controller(shown)
        guard wanted.parent == nil || wanted.view.isHidden else { return }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true
        if wanted.parent == nil {
            addChild(wanted)
            let child = wanted.view
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: view.topAnchor),
                child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        wanted.view.isHidden = false
        wanted.update()
        if hadFocus { wanted.focus() }
        for other in children where other !== wanted { other.view.isHidden = true }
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
    private(set) var buttons: [SidebarViewController.Content: NSButton] = [:]
    var onChoose: (SidebarViewController.Content) -> Void = { _ in }
    /// At the bottom, next to the panel it opens.
    let terminalButton: NSButton = StripButton(image: NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: "Terminal")!, target: nil, action: nil)
    var onTerminal: () -> Void = {}
    let gitButton: NSButton = StripButton(image: NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Git Log")!, target: nil, action: nil)
    var onGit: () -> Void = {}
    let badge: NSImageView = BadgeView()
    let reviewBadge: NSImageView = BadgeView()
    private(set) var waiting = 0
    private(set) var service = ReviewService.gitHub
    private(set) var running = 0

    init() {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, content) in SidebarViewController.Content.allCases.enumerated() {
            let button = StripButton(image: content.image,
                                     target: self, action: #selector(clicked(_:)))
            button.tag = index
            button.toolTip = "\(content.title) (\(content.shortcut))"
            button.setAccessibilityLabel(content.title)
            buttons[content] = button
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        terminalButton.target = self
        terminalButton.action = #selector(terminalClicked(_:))
        terminalButton.toolTip = "Terminal (\u{2318}4)"
        terminalButton.setAccessibilityLabel("Terminal")
        gitButton.target = self
        gitButton.action = #selector(gitClicked(_:))
        gitButton.toolTip = "Git Log (\u{2318}5)"
        gitButton.setAccessibilityLabel("Git Log")
        for badge in [badge, reviewBadge] {
            badge.isHidden = true
            badge.unregisterDraggedTypes()
        }
        for view in [terminalButton, gitButton, badge, reviewBadge] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let scripts = buttons[.scripts]!, reviews = buttons[.reviews]!
        NSLayoutConstraint.activate([
            terminalButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            terminalButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            gitButton.bottomAnchor.constraint(equalTo: terminalButton.topAnchor, constant: -6),
            gitButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.trailingAnchor.constraint(equalTo: scripts.trailingAnchor, constant: 3),
            badge.topAnchor.constraint(equalTo: scripts.topAnchor, constant: -2),
            reviewBadge.trailingAnchor.constraint(equalTo: reviews.trailingAnchor, constant: 3),
            reviewBadge.topAnchor.constraint(equalTo: reviews.topAnchor, constant: -2),
            widthAnchor.constraint(equalToConstant: Self.width),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `shown` is nil while the pane is hidden.
    func show(_ shown: SidebarViewController.Content?, hasScripts: Bool) {
        for (content, button) in buttons {
            button.state = content == shown ? .on : .off
            if content == .scripts, button.isHidden == hasScripts { button.isHidden = !hasScripts }
        }
        showBadge()
    }

    func showTerminal(_ isShown: Bool) { terminalButton.state = isShown ? .on : .off }
    func showGit(_ isShown: Bool) { gitButton.state = isShown ? .on : .off }

    /// How many scripts run, on their icon.
    func showRunning(_ count: Int) {
        guard count != running else { return }
        running = count
        badge.image = count > 0 ? CountBadge.image(count) : nil
        showBadge()
        let title = SidebarViewController.Content.scripts.title
        buttons[.scripts]?.toolTip = count > 0 ? "\(title): \(count) running" : "\(title) (\(SidebarViewController.Content.scripts.shortcut))"
        buttons[.scripts]?.setAccessibilityLabel(count > 0 ? "\(title), \(count) running" : title)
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
        buttons[.reviews]?.toolTip = count > 0 ? "\(title): \(count) waiting for your review" : "\(title) (\(SidebarViewController.Content.reviews.shortcut))"
        buttons[.reviews]?.setAccessibilityLabel(count > 0 ? "\(title), \(count) waiting for your review" : title)
    }

    private func showBadge() { badge.isHidden = running == 0 || buttons[.scripts]?.isHidden == true }

    @objc private func gitClicked(_ sender: NSButton) { onGit() }
    @objc private func terminalClicked(_ sender: NSButton) { onTerminal() }
    @objc private func clicked(_ sender: NSButton) { onChoose(SidebarViewController.Content.allCases[sender.tag]) }

    override func draw(_ dirtyRect: NSRect) {
        Theme.separator.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// Lets clicks through to the icon below it.
private final class BadgeView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A number in a capsule, green if nothing else is said.
enum CountBadge {
    static func image(_ count: Int, color: NSColor = NSColor(srgbRed: 0.12, green: 0.52, blue: 0.25, alpha: 1)) -> NSImage {
        let text = NSAttributedString(string: count > 99 ? "99+" : "\(count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor.white,
        ])
        let size = NSSize(width: max(14, text.size().width.rounded(.up) + 7), height: 14)
        return NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            let inner = text.size()
            text.draw(at: NSPoint(x: (rect.width - inner.width) / 2, y: (rect.height - inner.height) / 2))
            return true
        }
    }
}

private final class StripButton: NSButton {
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

    override func draw(_ dirtyRect: NSRect) {
        if state == .on {
            Theme.inactiveSelection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}
