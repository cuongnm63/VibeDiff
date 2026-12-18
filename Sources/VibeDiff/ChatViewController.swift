import AppKit
import VibeDiffCore

/// The chat pane: the conversation over the input. Starts Claude Code only when asked to.
final class ChatViewController: NSViewController {
    let session: ChatSession
    let textView = ChatTextView(usingTextLayoutManager: true)
    let input = ChatInputView()
    let problemView = ChatProblemView()
    var onShowTerminal: (() -> Void)?

    private let model: ProjectModel
    private let scroll = NSScrollView()
    private var renderer: ChatRenderer
    /// Changes the transcript has made since the last frame, in order.
    private var pending: [ChatChange] = []
    /// One clock for the controller's life, paused while nothing is pending.
    private(set) var displayLink: CADisplayLink?
    /// Ticks when no display link fires: a window off screen or a display asleep.
    private(set) var fallback: Timer?
    private lazy var frameTarget = FrameTarget(owner: self)
    /// The width all user bubbles were last rendered for.
    private var bubblesWidth: CGFloat = 0
    /// Whether the keyboard may be moved in this window; tests stand in for a key window, which a test process cannot have.
    var windowIsKey: (NSWindow) -> Bool = { $0.isKeyWindow }
    private var keyboardMove: KeyboardMove?
    private var keyboardTimer: Timer?
    /// Replaced by the problem view while there is a problem.
    private var scrollToInput: NSLayoutConstraint!
    private var shownProblem: ChatProblem?

    init(session: ChatSession, model: ProjectModel) {
        self.session = session
        self.model = model
        renderer = ChatRenderer(root: session.transcript.root)
        super.init(nibName: nil, bundle: nil)
        renderer = makeRenderer()
        // Off the main thread: a code block that closes while an answer streams is colored within the frame.
        Task.detached(priority: .utility) { SyntaxTree.prepareQueries() }
        session.onChange = { [weak self] changes in self?.schedule(changes) }
        session.onStateChange = { [weak self] in self?.showState() }
        input.onSend = { [weak self] text in self?.send(text) }
        input.onStop = { [weak self] in self?.session.stop() }
        input.onMode = { [weak self] mode in self?.session.setPermissionMode(mode) }
        input.onModel = { [weak self] value in self?.session.setModel(value) }
        textView.onLink = { [weak self] link in self?.open(link) }
        textView.onWidthChange = { [weak self] in self?.widthChanged() }
        problemView.onShowTerminal = { [weak self] in self?.onShowTerminal?() }
        problemView.onRestart = { [weak self] in self?.session.restart() }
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
        let menu = input.slashMenu
        menu.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(menu)
        scrollToInput = input.topAnchor.constraint(equalTo: scroll.bottomAnchor)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            background.topAnchor.constraint(equalTo: root.topAnchor),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scrollToInput,
            input.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            input.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            input.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            menu.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: ChatTheme.margin - 4),
            menu.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -(ChatTheme.margin - 4)),
            menu.bottomAnchor.constraint(equalTo: input.topAnchor, constant: 4),
        ])
        view = root
        showState()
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
        // Until Claude Code is restarted from the problem view, the text stays in the field.
        guard session.send(text) else { return NSSound.beep() }
        input.clear()
    }

    var isFrameClockRunning: Bool { displayLink.map { !$0.isPaused } ?? false }

    private func schedule(_ changes: [ChatChange]) {
        pending += changes
        // Without a view there is no frame to wait for.
        guard isViewLoaded else { return frameTick() }
        guard !isFrameClockRunning else { return }
        if displayLink == nil {
            let link = view.displayLink(target: frameTarget, selector: #selector(FrameTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            let timer = Timer(timeInterval: Self.idleInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.frameTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallback = timer
        }
        displayLink?.isPaused = false
        fallback?.fireDate = Date(timeIntervalSinceNow: 0.1)
    }

    /// The fallback timer waits this long while nothing is pending: in effect, it does not run.
    private static let idleInterval: TimeInterval = 86_400 * 365

    /// Applies what changed since the last frame; the clock runs again only when more changes come.
    func frameTick() {
        displayLink?.isPaused = true
        fallback?.fireDate = .distantFuture
        guard !pending.isEmpty else { return }
        let changes = pending
        pending = []
        apply(changes)
    }

    isolated deinit {
        displayLink?.invalidate()
        fallback?.invalidate()
        keyboardTimer?.invalidate()
    }

    private func makeRenderer() -> ChatRenderer {
        let made = ChatRenderer(root: session.transcript.root)
        made.onReady = { [weak self] id in
            guard let self, let index = session.transcript.items.lastIndex(where: { $0.id == id }) else { return }
            schedule([.updated(index)])
        }
        return made
    }

    private var containerWidth: CGFloat { textView.textContainer?.size.width ?? 0 }

    /// User bubbles are indented from the right edge and open cards are as wide as the text, so both are rendered again
    /// for the new width: TextKit does not size a card again while it is out of view.
    private func widthChanged() {
        guard containerWidth != bubblesWidth else { return }
        bubblesWidth = containerWidth
        let sized = session.transcript.items.indices.filter {
            switch session.transcript.items[$0].content {
            case .user, .card(_, .open): true
            default: false
            }
        }
        if !sized.isEmpty { schedule(sized.map { .updated($0) }) }
    }

    /// The one place changes reach the view.
    private func apply(_ changes: [ChatChange]) {
        if renderer.root != session.transcript.root {
            renderer = makeRenderer()
        }
        renderer.width = containerWidth
        let follows = isAtBottom
        let typing = cardFieldBeingTyped()
        textView.apply(changes, from: session.transcript, renderer: renderer)
        // Indexes in a batch can shift, so every open card is connected again.
        session.transcript.items.forEach(connectCard)
        if let typing { restore(typing) }
        if follows { textView.scrollToEndOfDocument(nil) }
    }

    private struct TypingInCard {
        let requestID: String, field: Int, selection: NSRange
        weak var oldField: NSTextField?
    }

    /// A card rendered again is a new view, which TextKit puts in the window only at its next layout.
    private struct KeyboardMove {
        let typing: TypingInCard
        let deadline: ContinuousClock.Instant
    }

    /// The card field that has the keyboard: a card rendered again is a new view, so the keyboard is moved to it.
    private func cardFieldBeingTyped() -> TypingInCard? {
        guard let editor = view.window?.firstResponder as? NSText, let field = editor.delegate as? NSTextField else { return nil }
        var ancestor = field.superview
        while let view = ancestor, !(view is ChatCardView) { ancestor = view.superview }
        guard let card = ancestor as? ChatCardView, card.isDescendant(of: textView),
              let index = card.fields.firstIndex(where: { $0 === field }) else { return nil }
        return TypingInCard(requestID: card.request.requestID, field: index, selection: editor.selectedRange, oldField: field)
    }

    private func restore(_ typing: TypingInCard) {
        keyboardMove = KeyboardMove(typing: typing, deadline: .now + .seconds(1))
        guard !moveKeyboard(), keyboardTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.moveKeyboard() }
        }
        RunLoop.main.add(timer, forMode: .common)
        keyboardTimer = timer
    }

    /// Returns true when there is nothing more to wait for: moved, not allowed, card gone, or out of time.
    private func moveKeyboard() -> Bool {
        guard let move = keyboardMove, ContinuousClock.now < move.deadline, let window = view.window,
              let card = openCard(move.typing.requestID), card.fields.indices.contains(move.typing.field) else { return stopMovingKeyboard() }
        let field = card.fields[move.typing.field]
        guard field.window === window else { return false }
        if windowIsKey(window), keyboardIsWhereTheRebuildLeftIt(window, oldField: move.typing.oldField),
           window.makeFirstResponder(field) {
            field.currentEditor()?.selectedRange = move.typing.selection
        }
        return stopMovingKeyboard()
    }

    /// Never takes the keyboard from somewhere the person has moved it since.
    private func keyboardIsWhereTheRebuildLeftIt(_ window: NSWindow, oldField: NSTextField?) -> Bool {
        let responder = window.firstResponder
        if responder == nil || responder === window || responder === textView { return true }
        guard let oldField, let editor = responder as? NSText else { return false }
        return editor.delegate === oldField
    }

    private func stopMovingKeyboard() -> Bool {
        keyboardMove = nil
        keyboardTimer?.invalidate()
        keyboardTimer = nil
        return true
    }

    private func openCard(_ requestID: String) -> ChatCardView? {
        session.transcript.items.last {
            if case .card(let request, .open) = $0.content { request.requestID == requestID } else { false }
        }.flatMap(cardView)
    }

    private func cardView(_ item: ChatItem) -> ChatCardView? {
        guard let range = textView.range(ofItem: item.id), range.length > 0 else { return nil }
        return (textView.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? ChatCardAttachment)?.card
    }

    private var isAtBottom: Bool {
        let visible = scroll.contentView.documentVisibleRect
        return visible.maxY >= textView.frame.height - 24
    }

    private func connectCard(_ item: ChatItem) {
        guard case .card(let request, .open) = item.content, let card = cardView(item) else { return }
        card.onAnswer = { [weak self] answer, summary in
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
        // Until `initialize` answers, there is nothing to choose from.
        let ready = session.hasInitialized && session.state == .running
        input.slashMenu.commands = ready ? session.commands : []
        input.showMode(session.permissionMode, enabled: ready)
        input.showModels(session.models, current: session.model, enabled: ready)
        if isViewLoaded { showProblem(session.problem) }
    }

    private func showProblem(_ problem: ChatProblem?) {
        guard problem != shownProblem else { return }
        shownProblem = problem
        guard let problem else {
            problemView.removeFromSuperview()
            scrollToInput.isActive = true
            return
        }
        problemView.show(problem)
        guard problemView.superview == nil else { return }
        scrollToInput.isActive = false
        problemView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(problemView, positioned: .below, relativeTo: input.slashMenu)
        NSLayoutConstraint.activate([
            problemView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            problemView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            problemView.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            problemView.bottomAnchor.constraint(equalTo: input.topAnchor),
        ])
    }

    private func open(_ link: ChatLink) {
        switch link {
        case .toggle(let id): session.toggle(id)
        case .tryAgain(let id): session.tryAgain(id)
        case .openFile(let path):
            if let file = model.files.first(where: { $0.path == path }) { model.selection = file } else { model.open(path: path, line: 1) }
        case .web(let url): NSWorkspace.shared.open(url)
        }
    }
}

/// Holds the controller weakly: a display link keeps its target.
private final class FrameTarget: NSObject {
    weak var owner: ChatViewController?

    init(owner: ChatViewController) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let owner else { return link.invalidate() }
        owner.frameTick()
    }
}

private final class BackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = ChatTheme.background.cgColor }
}

/// Why Claude Code cannot go on, and what can be done about it; shown above the input. The app never logs in by itself.
final class ChatProblemView: NSView {
    let message = NSTextField(wrappingLabelWithString: "")
    let detailsButton = NSButton(title: "Show Error Output", target: nil, action: nil)
    /// The last lines of Claude Code's error output, shown on request.
    let details = NSTextField(wrappingLabelWithString: "")
    var onShowTerminal: (() -> Void)?
    var onRestart: (() -> Void)?
    private let buttonRow = NSStackView()

    var buttons: [NSButton] { buttonRow.arrangedSubviews.compactMap { $0 as? NSButton } }
    var isShown: Bool { superview != nil && !isHiddenOrHasHiddenAncestor }

    override init(frame: NSRect) {
        super.init(frame: frame)
        message.font = ChatTheme.body
        message.textColor = ChatTheme.text
        message.isSelectable = true
        details.font = ChatTheme.code(ChatTheme.smallSize)
        details.textColor = ChatTheme.secondaryText
        details.isSelectable = true
        details.lineBreakMode = .byCharWrapping
        detailsButton.isBordered = false
        detailsButton.font = ChatTheme.small
        detailsButton.contentTintColor = ChatTheme.link
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails(_:))
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let stack = NSStackView(views: [message, detailsButton, details, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: ChatTheme.margin, bottom: 10, right: ChatTheme.margin)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * ChatTheme.margin),
            details.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * ChatTheme.margin),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Claude Code problem")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        ChatTheme.cardBackground.setFill()
        bounds.fill()
        ChatTheme.separator.setFill()
        NSRect(x: 0, y: isFlipped ? 0 : bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    func show(_ problem: ChatProblem) {
        let showTerminal = ("Show Terminal", #selector(showTerminal(_:)))
        let text: String, actions: [(String, Selector)]
        var output = ""
        switch problem {
        case .claudeNotFound:
            text = "Claude Code was not found. Install it, or check that your shell's PATH includes it."
            actions = [showTerminal, ("Try Again", #selector(restart(_:)))]
        case .notLoggedIn:
            text = "Claude Code is not logged in. Run `claude auth login` in the terminal, then send your message again."
            actions = [showTerminal]
        case .stopped(let exitCode, let errorOutput):
            text = exitCode.map { "Claude Code stopped (exit code \($0))." } ?? "Claude Code was stopped by a signal."
            output = errorOutput
            actions = [("Restart", #selector(restart(_:)))]
        case .failedToStart(let reason):
            text = "Claude Code could not start: \(reason)"
            actions = [showTerminal, ("Try Again", #selector(restart(_:)))]
        }
        message.stringValue = text
        details.stringValue = output
        details.isHidden = true
        detailsButton.isHidden = output.isEmpty
        detailsButton.title = "Show Error Output"
        buttonRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (title, action) in actions {
            let button = NSButton(title: title, target: self, action: action)
            button.controlSize = .small
            buttonRow.addArrangedSubview(button)
        }
    }

    @objc private func toggleDetails(_ sender: Any?) {
        details.isHidden.toggle()
        detailsButton.title = details.isHidden ? "Show Error Output" : "Hide Error Output"
    }

    @objc private func showTerminal(_ sender: Any?) { onShowTerminal?() }
    @objc private func restart(_ sender: Any?) { onRestart?() }
}
