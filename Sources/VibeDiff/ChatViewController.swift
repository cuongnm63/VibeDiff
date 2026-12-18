import AppKit
import VibeDiffCore

/// The chat pane: the conversation over the input. Starts Claude Code only when asked to.
final class ChatViewController: NSViewController {
    let session: ChatSession
    let textView = ChatTextView(usingTextLayoutManager: true)
    let input = ChatInputView()
    var onShowTerminal: (() -> Void)?

    private let model: ProjectModel
    private let scroll = NSScrollView()

    init(session: ChatSession, model: ProjectModel) {
        self.session = session
        self.model = model
        super.init(nibName: nil, bundle: nil)
        session.onChange = { [weak self] changes in self?.apply(changes) }
        session.onStateChange = { [weak self] in self?.showState() }
        input.onSend = { [weak self] text in self?.send(text) }
        input.onStop = { [weak self] in self?.session.stop() }
        textView.onLink = { [weak self] link in self?.open(link) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        textView.configure()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = ChatTheme.background
        scroll.translatesAutoresizingMaskIntoConstraints = false
        input.translatesAutoresizingMaskIntoConstraints = false
        input.setContentCompressionResistancePriority(.required, for: .vertical)
        let background = BackgroundView()
        background.wantsLayer = true
        background.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(background)
        root.addSubview(scroll)
        root.addSubview(input)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            background.topAnchor.constraint(equalTo: root.topAnchor),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            input.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            input.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            input.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            input.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    func startIfNeeded() {
        if session.state == .notStarted { session.start() }
    }

    func focus() {
        guard !input.textView.isHiddenOrHasHiddenAncestor else { return }
        view.window?.makeFirstResponder(input.textView)
    }

    var hasFocus: Bool {
        guard isViewLoaded, !view.isHiddenOrHasHiddenAncestor, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    private func send(_ text: String) {
        // Until a failed launch is explained and restarted, the text stays in the field.
        guard session.state != .ended else { return NSSound.beep() }
        session.send(text)
        input.clear()
    }

    /// The one place changes reach the view.
    private func apply(_ changes: [ChatChange]) {
        let follows = isAtBottom
        let reloaded = textView.apply(changes, from: session.transcript, renderer: ChatRenderer(root: session.transcript.root))
        if reloaded { session.transcript.items.forEach(connectCard) } else { connectCards(changes) }
        if follows { textView.scrollToEndOfDocument(nil) }
    }

    private var isAtBottom: Bool {
        let visible = scroll.contentView.documentVisibleRect
        return visible.maxY >= textView.frame.height - 24
    }

    private func connectCards(_ changes: [ChatChange]) {
        let items = session.transcript.items
        for case .inserted(let index) in changes where index < items.count {
            connectCard(items[index])
        }
        for case .updated(let index) in changes where index < items.count {
            connectCard(items[index])
        }
    }

    private func connectCard(_ item: ChatItem) {
        guard case .card(let request, .open) = item.content, let range = textView.range(ofItem: item.id), range.length > 0,
              let attachment = textView.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? ChatCardAttachment
        else { return }
        attachment.card.onAnswer = { [weak self] answer, summary in
            guard let self else { return false }
            session.answer(request.requestID, answer, summary: summary)
            let stillOpen = session.transcript.items.contains {
                if case .card(let open, .open) = $0.content { open.requestID == request.requestID } else { false }
            }
            if !stillOpen { focus() }
            return !stillOpen
        }
    }

    private func showState() {
        input.isBusy = session.isBusy
    }

    private func open(_ link: ChatLink) {
        switch link {
        case .toggle(let id): session.toggle(id)
        case .openFile(let path):
            if let file = model.files.first(where: { $0.path == path }) { model.selection = file } else { model.open(path: path, line: 1) }
        case .web(let url): NSWorkspace.shared.open(url)
        }
    }
}

private final class BackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = ChatTheme.background.cgColor }
}
