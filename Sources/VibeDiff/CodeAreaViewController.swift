import AppKit

/// The middle pane: the code, and the terminals and scripts below it when they are shown.
final class CodeAreaViewController: NSSplitViewController {
    static let defaultHeight: CGFloat = 220
    let panelItem: NSSplitViewItem
    private let store: WindowLayoutStore
    private var persists = false

    init(code: NSViewController, panel: NSViewController, store: WindowLayoutStore) {
        self.store = store
        panelItem = NSSplitViewItem(viewController: panel)
        super.init(nibName: nil, bundle: nil)
        let codeItem = NSSplitViewItem(viewController: code)
        codeItem.minimumThickness = 140
        codeItem.canCollapse = false
        panelItem.minimumThickness = 90
        panelItem.canCollapse = true
        panelItem.holdingPriority = NSLayoutConstraint.Priority(260)
        panelItem.isCollapsed = true
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        addSplitViewItem(codeItem)
        addSplitViewItem(panelItem)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isPanelShown: Bool { !panelItem.isCollapsed }

    /// `atLeast`: for a height that nobody chose yet.
    func showPanel(_ shown: Bool, atLeast height: CGFloat = 0) {
        guard shown == panelItem.isCollapsed else { return }
        persists = false
        panelItem.isCollapsed = !shown
        if shown {
            view.layoutSubtreeIfNeeded()
            splitView.setPosition(splitView.bounds.height - (store.panelHeight ?? max(height, Self.defaultHeight)) - splitView.dividerThickness, ofDividerAt: 0)
            persists = true
        }
    }

    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect,
                            ofDividerAt dividerIndex: Int) -> NSRect {
        splitView.grabArea(of: drawnRect)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        let height = panelItem.viewController.view.frame.height
        // Only a drag of the divider is a choice; a smaller window is not.
        if persists, !panelItem.isCollapsed, height >= panelItem.minimumThickness, NSApp.currentEvent?.type == .leftMouseDragged {
            store.panelHeight = height
        }
    }
}
