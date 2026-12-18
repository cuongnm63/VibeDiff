import AppKit

/// The right pane: Chat or Terminal under a switch. Each side starts the first time it is shown; the chat only while the pane is open.
final class RightPaneViewController: NSViewController {
    enum Content: String { case chat, terminal }

    let chat: ChatViewController
    let terminal: TerminalViewController
    let control = NSSegmentedControl(labels: ["Chat", "Terminal"], trackingMode: .selectOne, target: nil, action: nil)
    private(set) var content: Content
    private let store: WindowLayoutStore
    private let container = NSView()
    /// Set by the first start, so layout during the window's setup starts nothing.
    private var starts = false

    init(chat: ChatViewController, terminal: TerminalViewController, store: WindowLayoutStore) {
        self.chat = chat
        self.terminal = terminal
        self.store = store
        content = store.rightPane
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        let header = HeaderView()
        header.translatesAutoresizingMaskIntoConstraints = false
        control.target = self
        control.action = #selector(controlChanged(_:))
        control.controlSize = .small
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel("Right pane")
        control.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(control)
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)
        root.addSubview(container)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 32),
            control.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            control.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            control.widthAnchor.constraint(equalToConstant: 180),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: header.bottomAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        place(content)
    }

    func show(_ content: Content) {
        self.content = content
        store.rightPane = content
        if isViewLoaded { place(content) }
        startShown()
    }

    func focus() {
        switch content {
        case .chat: chat.focus()
        case .terminal: terminal.focus()
        }
    }

    var hasFocus: Bool {
        switch content {
        case .chat: chat.hasFocus
        case .terminal: terminal.hasFocus
        }
    }

    /// Starts the shown side; the chat waits until the pane is open, the terminal's shell until it has its size.
    func startShown() {
        starts = true
        switch content {
        case .chat:
            if isViewLoaded, view.window != nil, !view.isHiddenOrHasHiddenAncestor { chat.startIfNeeded() }
        case .terminal:
            terminal.startShell()
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if starts, content == .chat { startShown() }
    }

    private func place(_ content: Content) {
        control.selectedSegment = content == .chat ? 0 : 1
        let shown: NSViewController = content == .chat ? chat : terminal
        let hidden: NSViewController = content == .chat ? terminal : chat
        if shown.parent == nil {
            addChild(shown)
            let child = shown.view
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                child.topAnchor.constraint(equalTo: container.topAnchor),
                child.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }
        let hadFocus = hidden.parent != nil && (hidden === chat ? chat.hasFocus : terminal.hasFocus)
        shown.view.isHidden = false
        if hidden.parent != nil { hidden.view.isHidden = true }
        if hadFocus { focus() }
    }

    @objc private func controlChanged(_ sender: NSSegmentedControl) {
        show(sender.selectedSegment == 0 ? .chat : .terminal)
        focus()
    }
}

private final class HeaderView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        ChatTheme.background.setFill()
        bounds.fill()
        ChatTheme.separator.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
    }
}
