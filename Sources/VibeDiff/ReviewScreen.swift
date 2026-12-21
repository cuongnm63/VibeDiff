import AppKit
import VibeDiffCore

/// The pull requests: their list and the chosen one, in place of everything that belongs to the project.
final class ReviewScreen: NSViewController, NSSplitViewDelegate {
    static let defaultListWidth: CGFloat = 330
    private static let narrowest: (list: CGFloat, page: CGFloat) = (240, 560)
    let list: ReviewsViewController
    /// Its own chats, apart from those of the project.
    let chat: RightPaneViewController
    private let store: WindowLayoutStore
    private let split = IslandSplitView()
    let listIsland = NSView(), pageIsland = NSView()
    /// Made when it is first asked for.
    private(set) var chatIsland: NSView?
    private let emptyLabel = NSTextField(labelWithString: "")
    private(set) var review: PullRequestViewController?
    private var isPlaced = false

    init(list: ReviewsViewController, chat: RightPaneViewController, store: WindowLayoutStore) {
        self.list = list
        self.chat = chat
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        split.isVertical = true
        split.delegate = self
        for island in [listIsland, pageIsland] { island.becomeIsland() }
        addChild(list)
        fill(listIsland, with: list.view)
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

    /// Called when the service is another one.
    func describe() { emptyLabel.stringValue = "Choose a \(list.monitor.service.request) at the left" }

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

    // MARK: The chosen one

    func show(_ new: PullRequestViewController) {
        guard review !== new else { return }
        loadViewIfNeeded()
        close()
        review = new
        addChild(new)
        fill(pageIsland, with: new.view)
        emptyLabel.isHidden = true
    }

    /// False when there is none.
    @discardableResult
    func close() -> Bool {
        guard let review else { return false }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: review.view) == true
        review.closeDiff()
        review.view.removeFromSuperview()
        review.removeFromParent()
        self.review = nil
        emptyLabel.isHidden = false
        if hadFocus { list.focus() }
        return true
    }

    // MARK: The chat

    var isChatShown: Bool { chatIsland?.isHidden == false }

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

    // MARK: The gaps between them

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { index == 0 ? Self.narrowest.list : listIsland.frame.maxX + Island.gap + Self.narrowest.page }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        index == 0 ? (isChatShown ? chat.view.frame.minX - Island.gap : splitView.bounds.width) - Self.narrowest.page : splitView.bounds.width - 280
    }
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect { splitView.grabArea(of: drawnRect) }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Only a drag of the divider is a choice.
        if isPlaced, NSApp.currentEvent?.type == .leftMouseDragged { store.reviewsWidth = listIsland.frame.width }
    }
}

// MARK: The two screens, and where the keyboard is

extension ProjectWindowController {
    /// The pull requests are on screen, and nothing of the project.
    var isReviewing: Bool { sidebar.shown == .reviews }

    /// Back to the project, with the list that was there before; false when it is on screen already.
    @discardableResult
    func showProject() -> Bool {
        guard isReviewing else { return false }
        sidebar.show(sidebar.previous)
        showSidebar()
        return true
    }

    /// After every change of the list that is chosen.
    func showScreen() {
        guard screens.showsReviews != isReviewing else { return }
        screens.showsReviews = isReviewing
        if isReviewing {
            screens.view.layoutSubtreeIfNeeded()
            reviewScreen.place()
        }
        threadPopover?.close()
        code.closeChange()
        // The keyboard must not stay in what is hidden.
        if (window?.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor != false { if isReviewing { sidebar.reviews.focus() } else { code.focus() } }
    }

    enum Area: CaseIterable { case lists, scripts, code, panel, chat, reviews, review, reviewChat }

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
        }
    }

    /// Where the keyboard is.
    var focusedArea: Area? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        return Area.allCases.first { area in island(area).map(responder.isDescendant) == true }
    }

    /// A dropdown takes the keyboard for a moment, but the window stays the main one.
    func showFocus() {
        let focused = window?.isMainWindow == true ? focusedArea : nil
        for area in Area.allCases { island(area)?.showsFocusRing = area == focused }
    }

    /// Control-Tab in an area with tabs of its own; false where it is for the files.
    func stepInArea(_ offset: Int) -> Bool {
        switch focusedArea {
        case .chat, .reviewChat: chatPane.step(offset)
        case .panel: panel.step(offset)
        case .lists: showSidebar(sidebar.shown == .files ? .changes : .files)
        case .reviews, .review: break
        default: return isReviewing
        }
        return true
    }
}
