import AppKit
import VibeDiffCore

/// A list and the chosen one of what it lists, in place of the files and the code of the project. The chat stays beside it.
class ListScreen: NSViewController, NSSplitViewDelegate {
    static let defaultListWidth: CGFloat = 330
    fileprivate static let narrowest: (list: CGFloat, page: CGFloat) = (200, 400)
    private let listController: any NSViewController & SidebarList
    fileprivate let store: WindowLayoutStore
    fileprivate let split = IslandSplitView()
    let listIsland = NSView(), pageIsland = NSView()
    private let emptyLabel = NSTextField(labelWithString: "")
    fileprivate(set) var page: NSViewController?
    /// The width that the list was fitted to.
    private var placedWidth: CGFloat = 0
    private var isPlacing = false

    init(_ list: any NSViewController & SidebarList, store: WindowLayoutStore) {
        listController = list
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        split.isVertical = true
        split.delegate = self
        for island in [listIsland, pageIsland] { island.becomeIsland() }
        addChild(listController)
        fill(listIsland, with: listController.view)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        pageIsland.addSubview(emptyLabel)
        NSLayoutConstraint.activate([emptyLabel.centerXAnchor.constraint(equalTo: pageIsland.centerXAnchor), emptyLabel.centerYAnchor.constraint(equalTo: pageIsland.centerYAnchor)])
        split.addArrangedSubview(listIsland)
        split.addArrangedSubview(pageIsland)
        split.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        view = split
        describe()
    }

    private func fill(_ outer: NSView, with inner: NSView) {
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        outer.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: outer.topAnchor), inner.bottomAnchor.constraint(equalTo: outer.bottomAnchor),
            inner.leadingAnchor.constraint(equalTo: outer.leadingAnchor), inner.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
        ])
    }

    /// Where the page would be, while none is chosen.
    fileprivate var emptyText: String { "" }
    func describe() { emptyLabel.stringValue = emptyText }

    override func viewDidLayout() {
        super.viewDidLayout()
        place()
    }

    /// As wide as chosen, if that leaves room for the page. Also when it comes on screen, which lays nothing out.
    func place() {
        // Hidden, it has not the size of the window yet.
        let width = split.bounds.width
        guard width != placedWidth, width > 0, !view.isHiddenOrHasHiddenAncestor else { return }
        placedWidth = width
        isPlacing = true
        split.setPosition(max(Self.narrowest.list, min(store.reviewsWidth ?? Self.defaultListWidth, width - Island.gap - Self.narrowest.page)), ofDividerAt: 0)
        isPlacing = false
    }

    fileprivate func open(_ new: NSViewController) {
        guard page !== new else { return }
        loadViewIfNeeded()
        close()
        page = new
        addChild(new)
        fill(pageIsland, with: new.view)
        emptyLabel.isHidden = true
    }

    /// False when there is none.
    @discardableResult
    func close() -> Bool {
        guard let page else { return false }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: page.view) == true
        page.view.removeFromSuperview()
        page.removeFromParent()
        self.page = nil
        emptyLabel.isHidden = false
        if hadFocus { listController.focus() }
        return true
    }

    // MARK: The gap between them

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { Self.narrowest.list }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { max(Self.narrowest.list, splitView.bounds.width - Island.gap - Self.narrowest.page) }
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect { splitView.grabArea(of: drawnRect) }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Only a drag of this divider is a choice, not of the one beside the chat.
        if !isPlacing, split.bounds.width == placedWidth, NSApp.currentEvent?.type == .leftMouseDragged { store.reviewsWidth = listIsland.frame.width }
    }
}

/// The issues of Linear.
final class IssueScreen: ListScreen {
    init(list: IssuesViewController, store: WindowLayoutStore) { super.init(list, store: store) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override fileprivate var emptyText: String { "Choose an issue at the left" }
    var issue: IssueViewController? { page as? IssueViewController }
    func show(_ new: IssueViewController) { open(new) }
}

final class ReviewScreen: ListScreen {
    let list: ReviewsViewController

    init(list: ReviewsViewController, store: WindowLayoutStore) {
        self.list = list
        super.init(list, store: store)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override fileprivate var emptyText: String { "Choose a \(list.monitor.service.request) at the left" }
    var review: PullRequestViewController? { page as? PullRequestViewController }
    func show(_ new: PullRequestViewController) { open(new) }

    @discardableResult
    override func close() -> Bool {
        review?.closeDiff()
        return super.close()
    }
}

// MARK: The screens, and where the keyboard is

extension ProjectWindowController {
    /// The pull requests are on screen, and of the project only its chat.
    var isReviewing: Bool { sidebar.shown == .reviews }
    /// The issues are.
    var isOnIssues: Bool { sidebar.shown == .issues }
    var isInProject: Bool { !sidebar.shown.isScreen }

    /// Back to the project, with the list that was there before; false when it is on screen already.
    @discardableResult
    func showProject() -> Bool {
        guard !isInProject else { return false }
        sidebar.show(sidebar.previous)
        showSidebar()
        return true
    }

    /// After every change of the list that is chosen.
    func showScreen() {
        guard split.screens.shown != sidebar.shown else { return }
        let was = split.screens.shown
        split.show(sidebar.shown, keepsSide: rightPane.hasFocus)
        guard was.isScreen || sidebar.shown.isScreen else { return }
        if let screen = isReviewing ? reviewScreen : isOnIssues ? issueScreen : nil {
            split.view.layoutSubtreeIfNeeded()
            screen.place()
            rightPane.startShown()
        }
        threadPopover?.close()
        code.closeChange()
        // The keyboard must not stay in what is hidden.
        if (window?.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor != false { if isInProject { code.focus() } else { sidebar.focus() } }
    }

    /// Gives the keyboard to what stands beside the chat.
    func focusScreen() {
        if isReviewing { reviewScreen.review?.focus() ?? sidebar.focus() } else if isOnIssues { issueScreen.issue?.focus() ?? sidebar.focus() } else { code.focus() }
    }

    enum Area: CaseIterable { case lists, scripts, code, panel, chat, reviews, review, issues, issue }

    private func island(_ area: Area) -> NSView? {
        switch area {
        case .lists: sidebar.lists
        case .scripts: sidebar.scripts.viewIfLoaded
        case .code: fileTabs.viewIfLoaded
        case .panel: panel.viewIfLoaded
        case .chat: rightPane.viewIfLoaded
        case .reviews: reviewScreen.listIsland
        case .review: reviewScreen.pageIsland
        case .issues: issueScreen.listIsland
        case .issue: issueScreen.pageIsland
        }
    }

    /// Where the keyboard is.
    var focusedArea: Area? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        return Area.allCases.first { area in island(area).map(responder.isDescendant) == true }
    }

    /// Control-Tab in an area with tabs of its own; false where it is for the files.
    func stepInArea(_ offset: Int) -> Bool {
        switch focusedArea {
        case .chat: rightPane.step(offset)
        case .panel: panel.step(offset)
        case .lists: showSidebar(sidebar.shown == .files ? .changes : .files)
        case .reviews, .review, .issues, .issue: break
        default: return !isInProject
        }
        return true
    }
}
