import AppKit
import VibeDiffCore

/// Below the code: a tab per script, and the output of the chosen one.
final class RunPanelViewController: NSViewController {
    private let runner: ScriptRunner
    var onHide: () -> Void = {}
    private let tabs = NSStackView()
    private let container = NSView()
    private(set) var tabViews: [RunTab] = []

    init(runner: ScriptRunner) {
        self.runner = runner
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        let header = RunHeaderView()
        tabs.spacing = 2
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = tabs
        let hide = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Hide")!, target: self, action: #selector(hide(_:)))
        hide.isBordered = false
        hide.refusesFirstResponder = true
        hide.toolTip = "Hide the run panel; scripts go on"
        hide.contentTintColor = .secondaryLabelColor
        for (view, parent) in [(header, root), (container, root), (scroll, header), (hide, header)] as [(NSView, NSView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        tabs.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 30),
            scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 6),
            scroll.topAnchor.constraint(equalTo: header.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -1),
            scroll.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -6),
            tabs.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            tabs.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            tabs.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
            hide.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8),
            hide.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            hide.widthAnchor.constraint(equalToConstant: 22),
            container.topAnchor.constraint(equalTo: header.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        update()
    }

    func update() {
        guard isViewLoaded else { return }
        if tabViews.map(\.run) != runner.runs {
            tabViews.forEach { $0.removeFromSuperview() }
            tabViews = runner.runs.map { run in
                let tab = RunTab(run: run)
                tab.onChoose = { [weak self] in self?.runner.show(run.script) }
                tab.onClose = { [weak self] in self?.runner.close(run) }
                return tab
            }
            tabViews.forEach(tabs.addArrangedSubview)
            for child in children where !runner.runs.contains(where: { $0 === child }) {
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
        }
        for tab in tabViews { tab.show(title: runner.title(tab.run.script), isShown: tab.run === runner.shown) }
        place()
    }

    private func place() {
        if let shown = runner.shown, shown.parent == nil {
            addChild(shown)
            let child = shown.view
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: container.topAnchor),
                child.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }
        for child in children { child.view.isHidden = child !== runner.shown }
    }

    @objc private func hide(_ sender: Any?) { onHide() }
}

private final class RunHeaderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        Theme.separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

/// A tab: a dot while the script runs, its name, and a button that ends and closes it.
final class RunTab: NSView {
    let run: ScriptRun
    var onChoose: () -> Void = {}
    var onClose: () -> Void = {}
    private let dot = NSImageView()
    private let label = NSTextField(labelWithString: "")
    let closeButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Stop and close")!, target: nil, action: nil)
    private var isShown = false

    init(run: ScriptRun) {
        self.run = run
        super.init(frame: .zero)
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Running")
        dot.symbolConfiguration = .init(pointSize: 6, weight: .regular)
        label.font = .systemFont(ofSize: 12)
        closeButton.symbolConfiguration = .init(pointSize: 9, weight: .medium)
        closeButton.isBordered = false
        closeButton.refusesFirstResponder = true
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.toolTip = "Stop and close"
        let stack = NSStackView(views: [dot, label, closeButton])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 29),
        ])
        setAccessibilityRole(.radioButton)
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(title: String, isShown: Bool) {
        self.isShown = isShown
        label.stringValue = title
        label.textColor = isShown ? .labelColor : .secondaryLabelColor
        dot.contentTintColor = switch run.state {
        case .starting, .running, .stopping: .systemGreen
        case .failed: .systemRed
        case .ended(exitCode: let code): (code ?? 0) == 0 ? .tertiaryLabelColor : .systemRed
        }
        setAccessibilityLabel(title)
        setAccessibilityValue(isShown)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isShown else { return }
        NSColor.controlAccentColor.setFill()
        NSRect(x: 4, y: 0, width: bounds.width - 8, height: 2).fill()
    }

    override func mouseDown(with event: NSEvent) { onChoose() }
    override func accessibilityPerformPress() -> Bool { onChoose(); return true }
    @objc private func close(_ sender: Any?) { onClose() }
}

/// The middle pane: the code, and the run panel below it once a script was started.
final class CodeAreaViewController: NSSplitViewController {
    static let defaultHeight: CGFloat = 220
    let runItem: NSSplitViewItem
    private let store: WindowLayoutStore
    private var persists = false

    init(code: NSViewController, run: NSViewController, store: WindowLayoutStore) {
        self.store = store
        runItem = NSSplitViewItem(viewController: run)
        super.init(nibName: nil, bundle: nil)
        let codeItem = NSSplitViewItem(viewController: code)
        codeItem.minimumThickness = 140
        codeItem.canCollapse = false
        runItem.minimumThickness = 90
        runItem.canCollapse = true
        runItem.holdingPriority = NSLayoutConstraint.Priority(260)
        runItem.isCollapsed = true
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        addSplitViewItem(codeItem)
        addSplitViewItem(runItem)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isRunShown: Bool { !runItem.isCollapsed }

    func showRun(_ shown: Bool) {
        guard shown == runItem.isCollapsed else { return }
        persists = false
        runItem.isCollapsed = !shown
        if shown {
            view.layoutSubtreeIfNeeded()
            splitView.setPosition(splitView.bounds.height - (store.runPanelHeight ?? Self.defaultHeight) - splitView.dividerThickness, ofDividerAt: 0)
            persists = true
        }
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        let height = runItem.viewController.view.frame.height
        // Only a drag of the divider is a choice; a smaller window is not.
        if persists, !runItem.isCollapsed, height >= runItem.minimumThickness, notification.userInfo?["NSSplitViewDividerIndex"] != nil {
            store.runPanelHeight = height
        }
    }
}
