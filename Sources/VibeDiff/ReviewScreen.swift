import AppKit
import VibeDiffCore

/// A list and the chosen one of what it lists, in place of everything that belongs to the project.
class ListScreen: NSViewController, NSSplitViewDelegate {
    static let defaultListWidth: CGFloat = 330
    fileprivate static let narrowest: (list: CGFloat, page: CGFloat) = (240, 560)
    private let listController: any NSViewController & SidebarList
    fileprivate let store: WindowLayoutStore
    fileprivate let split = IslandSplitView()
    let listIsland = NSView(), pageIsland = NSView()
    private let emptyLabel = NSTextField(labelWithString: "")
    fileprivate(set) var page: NSViewController?
    private var isPlaced = false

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

    /// Also when it comes on screen, which lays nothing out.
    func place() {
        // Hidden, it has not the size of the window yet.
        guard !isPlaced, !view.isHidden, split.bounds.width > Self.narrowest.list + Self.narrowest.page else { return }
        isPlaced = true
        split.setPosition(store.reviewsWidth ?? Self.defaultListWidth, ofDividerAt: 0)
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

    // MARK: The gaps between them

    /// Where the page ends.
    fileprivate var pageEnd: CGFloat { split.bounds.width }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { index == 0 ? Self.narrowest.list : listIsland.frame.maxX + Island.gap + Self.narrowest.page }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { index == 0 ? pageEnd - Self.narrowest.page : splitView.bounds.width - 280 }
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect { splitView.grabArea(of: drawnRect) }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Only a drag of the divider is a choice.
        if isPlaced, NSApp.currentEvent?.type == .leftMouseDragged { store.reviewsWidth = listIsland.frame.width }
    }
}

/// The issues of Linear. Work on one happens in the project, so there is no chat here.
final class IssueScreen: ListScreen {
    init(list: IssuesViewController, store: WindowLayoutStore) { super.init(list, store: store) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override fileprivate var emptyText: String { "Choose an issue at the left" }
    var issue: IssueViewController? { page as? IssueViewController }
    func show(_ new: IssueViewController) { open(new) }
}

final class ReviewScreen: ListScreen {
    let list: ReviewsViewController
    /// Its own chats, apart from those of the project.
    let chat: RightPaneViewController
    /// Made when it is first asked for.
    private(set) var chatIsland: NSView?

    init(list: ReviewsViewController, chat: RightPaneViewController, store: WindowLayoutStore) {
        self.list = list
        self.chat = chat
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

    // MARK: The chat

    var isChatShown: Bool { chatIsland?.isHidden == false }
    override fileprivate var pageEnd: CGFloat { isChatShown ? chat.view.frame.minX - Island.gap : super.pageEnd }

    func showChat(_ shows: Bool) {
        guard shows != isChatShown else { return }
        loadViewIfNeeded()
        if chatIsland == nil {
            addChild(chat)
            chat.view.becomeIsland()
            chat.view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            split.addArrangedSubview(chat.view)
            split.setHoldingPriority(NSLayoutConstraint.Priority(261), forSubviewAt: 2)
            chatIsland = chat.view
        }
        chatIsland?.isHidden = !shows
        split.adjustSubviews()
        guard shows else { return }
        view.layoutSubtreeIfNeeded()
        split.setPosition(split.bounds.width - Island.gap - (store.sideWidth ?? MainSplitViewController.defaultSideWidth), ofDividerAt: 1)
        view.layoutSubtreeIfNeeded()
        chat.startShown()
    }
}

// MARK: The screens, and where the keyboard is

extension ProjectWindowController {
    /// The pull requests are on screen, and nothing of the project.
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
        guard screens.shown != sidebar.shown else { return }
        let was = screens.shown
        screens.shown = sidebar.shown
        guard was.isScreen || sidebar.shown.isScreen else { return }
        if let screen = isReviewing ? reviewScreen : isOnIssues ? issueScreen : nil {
            screens.view.layoutSubtreeIfNeeded()
            screen.place()
        }
        threadPopover?.close()
        code.closeChange()
        // The keyboard must not stay in what is hidden.
        if (window?.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor != false { if isInProject { code.focus() } else { sidebar.focus() } }
    }

    enum Area: CaseIterable { case lists, scripts, code, panel, chat, reviews, review, reviewChat, issues, issue }

    private func island(_ area: Area) -> NSView? {
        switch area {
        case .lists: sidebar.lists
        case .scripts: sidebar.scripts.viewIfLoaded
        case .code: fileTabs.viewIfLoaded
        case .panel: panel.viewIfLoaded
        case .chat: rightPane.viewIfLoaded
        case .reviews: reviewScreen.listIsland
        case .review: reviewScreen.pageIsland
        case .reviewChat: reviewScreen.chatIsland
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
        case .chat, .reviewChat: chatPane.step(offset)
        case .panel: panel.step(offset)
        case .lists: showSidebar(sidebar.shown == .files ? .changes : .files)
        case .reviews, .review, .issues, .issue: break
        default: return !isInProject
        }
        return true
    }
}
