import AppKit
import VibeDiffCore

/// The chat pane: the conversation over the input. Starts Claude Code only when asked to.
final class ChatViewController: NSViewController {
    let session: ChatSession
    let textView = ChatTextView(usingTextLayoutManager: true)
    let input = ChatInputView()
    let problemView = ChatProblemView()
    var onShowTerminal: (() -> Void)?
    var onLogIn: (() -> Void)?
    /// Who it talks as, for good; only the name can change. nil: as the shell has it.
    var account: ClaudeAccount?
    /// What the tab shows may have changed: the title, or whether Claude works or waits.
    var onStatus: (() -> Void)?
    /// The mode or the model was chosen in the menus.
    var onChoice: (PermissionMode?, String?) -> Void = { _, _ in }
    /// Skills that another account has and this one does not.
    var skillsElsewhere: () -> [SlashCommand] = { [] }
    /// Claude Code has it only in its own terminal window.
    static let resumeCommand = SlashCommand(name: "resume", description: "Continue an earlier conversation of this project", aliases: ["continue"])
    private(set) var resumeMenu: ResumeMenu?
    /// Shows the conversation here or in another tab.
    var onResume: (EarlierConversation) -> Void = { _ in }
    private var hadOpenCard = false
    /// A turn runs or a card waits for an answer.
    var isBusy: Bool { session.isBusy || session.hasOpenCard }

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
    private var hasNewWidth = false
    /// Told how long each frame's work ran on the main thread; for tests.
    var onFrame: ((Duration) -> Void)?
    /// Whether the keyboard may be moved in this window; tests stand in for a key window, which a test process cannot have.
    var windowIsKey: (NSWindow) -> Bool = { $0.isKeyWindow }
    private var keyboardMove: KeyboardMove?
    /// After a card was rendered again, how long its field gets the keyboard back.
    var keyboardPatience: Duration = .seconds(1)
    private var keyboardTimer: Timer?
    /// Replaced by the problem view while there is a problem.
    private var scrollToInput: NSLayoutConstraint!
    private var shownProblem: ChatProblem?

    init(session: ChatSession, model: ProjectModel, account: ClaudeAccount? = nil) {
        self.account = account
        self.session = session
        self.model = model
        renderer = ChatRenderer(root: session.transcript.root)
        super.init(nibName: nil, bundle: nil)
        renderer = makeRenderer()
        // Off the main thread, so the first answer renders within a frame.
        Task.detached(priority: .utility) { ChatMarkdown.prepare() }
        session.onChange = { [weak self] changes in self?.schedule(changes) }
        session.onStateChange = { [weak self] in self?.showState() }
        input.ownCommands = [Self.resumeCommand.name]
        input.onSend = { [weak self] text in self?.send(text) }
        input.onStop = { [weak self] in self?.session.stop() }
        input.onMode = { [weak self] mode in
            self?.session.setPermissionMode(mode)
            self?.onChoice(mode, nil)
        }
        input.onModel = { [weak self] value in
            self?.session.setModel(value)
            self?.onChoice(nil, value)
        }
        input.chosenModel = session.wantedModel
        textView.onLink = { [weak self] link in self?.open(link) }
        textView.onWidthChange = { [weak self] in self?.widthChanged() }
        problemView.onShowTerminal = { [weak self] in self?.onShowTerminal?() }
        problemView.onLogIn = { [weak self] in self?.onLogIn?() }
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
        // A command takes what follows it as its arguments.
        if let resume = text.wholeMatch(of: /\s*\/(?:resume|continue)(?:\s+(.*))?\s*/) { return showConversations(matching: String(resume.1 ?? "")) }
        let isCommand = text.firstMatch(of: /^\/[\w:.-]+(\s|$)/) != nil
        guard session.send(text, context: isCommand ? [] : input.context) else { return NSSound.beep() }
        input.clear()
        if !isCommand { input.clearAttachments() }
    }

    // MARK: Earlier conversations

    private func showConversations(matching text: String) {
        closeResumeMenu()
        input.clear()
        let menu = ResumeMenu()
        menu.translatesAutoresizingMaskIntoConstraints = false
        menu.onClose = { [weak self] in
            self?.closeResumeMenu()
            self?.focus()
        }
        menu.onChoose = { [weak self] chosen in
            self?.closeResumeMenu()
            self?.onResume(chosen)
        }
        view.addSubview(menu)
        NSLayoutConstraint.activate([
            menu.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ChatTheme.margin - 4),
            menu.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -(ChatTheme.margin - 4)),
            menu.bottomAnchor.constraint(equalTo: input.topAnchor, constant: 4),
            menu.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: 8),
        ])
        resumeMenu = menu
        menu.list.insertText(text)
        view.window?.makeFirstResponder(menu.list)
        Task { [weak self, weak menu, session] in
            let found = await session.earlierConversations()
            guard let self, let menu, menu === resumeMenu else { return }
            menu.show(found) { session.isOpenElsewhere($0) ? "open" : nil }
        }
    }

    func closeResumeMenu() {
        resumeMenu?.removeFromSuperview()
        resumeMenu = nil
    }

    var isFrameClockRunning: Bool { displayLink.map { !$0.isPaused } ?? false }

    private func schedule(_ changes: [ChatChange]) {
        pending += changes
        requestFrame()
    }

    private func requestFrame() {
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
        // Waiting items are rendered at about the frame rate also where the display link is slow or stopped.
        fallback?.fireDate = Date(timeIntervalSinceNow: pending.isEmpty && textView.hasWaitingItems ? 1.0 / 60 : 0.1)
    }

    /// The fallback timer waits this long while nothing is pending: in effect, it does not run.
    private static let idleInterval: TimeInterval = 86_400 * 365

    /// Time a frame spends rendering items; the rest wait for the next frame, so a long history never blocks.
    static let renderBudget: Duration = .milliseconds(6)

    /// Applies what changed since the last frame; the clock runs again only when more changes come or items wait.
    func frameTick() {
        displayLink?.isPaused = true
        fallback?.fireDate = .distantFuture
        guard !pending.isEmpty || textView.hasWaitingItems else { return }
        let started = ContinuousClock.now
        defer { onFrame?(.now - started) }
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

    /// User bubbles are indented from the right edge, tables and open cards are as wide as the text, so they are rendered again
    /// for the new width: TextKit does not size a card again while it is out of view.
    private func widthChanged() {
        guard containerWidth != bubblesWidth else { return }
        bubblesWidth = containerWidth
        let sized = session.transcript.items.indices.filter {
            switch session.transcript.items[$0].content {
            case .user, .notSent, .card(_, .open): true
            case .text(let markdown, streaming: false): markdown.contains("|")
            default: false
            }
        }
        guard !sized.isEmpty else { return }
        hasNewWidth = true
        schedule(sized.map { .updated($0) })
    }

    /// The one place changes reach the view.
    private func apply(_ changes: [ChatChange]) {
        if renderer.root != session.transcript.root {
            renderer = makeRenderer()
        }
        renderer.width = containerWidth
        let follows = textView.followsEnd
        let typing = cardFieldBeingTyped()
        // Without a view nothing is on screen, and there is no frame to wait for.
        let deadline = isViewLoaded ? ContinuousClock.now + Self.renderBudget : nil
        let change = { [self] in _ = textView.apply(changes, from: session.transcript, renderer: renderer, until: deadline) }
        if hasNewWidth { textView.keepingPlace(change) } else { change() }
        hasNewWidth = false
        if changes.contains(where: { if case .removed = $0 { true } else { false } }) {
            renderer.forgetDrafts(exceptFor: Set(session.transcript.items.compactMap {
                if case .card(let request, .open) = $0.content { request.requestID } else { nil }
            }))
        }
        // Indexes in a batch can shift, so every open card is connected again.
        session.transcript.items.forEach(connectCard)
        if let typing { restore(typing) }
        if follows { textView.followEnd() }
        if textView.hasWaitingItems { requestFrame() }
        if session.hasOpenCard != hadOpenCard {
            hadOpenCard.toggle()
            onStatus?()
        }
    }

    private struct TypingInCard {
        let requestID: String, field: Int
        var selection: NSRange
        weak var oldField: NSTextField?
    }

    /// A card rendered again is a new view, which TextKit puts in the window only at its next layout.
    private struct KeyboardMove {
        var typing: TypingInCard
        /// The field has had the keyboard. TextKit can take the card out of the window and put it back in a later layout, which drops it again.
        var hasArrived = false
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
        keyboardMove = KeyboardMove(typing: typing, deadline: .now + keyboardPatience)
        guard !moveKeyboard(), keyboardTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.moveKeyboard() }
        }
        RunLoop.main.add(timer, forMode: .common)
        keyboardTimer = timer
    }

    /// Returns true when there is nothing more to wait for: not allowed, moved by the person, card gone, or out of time.
    private func moveKeyboard() -> Bool {
        guard var move = keyboardMove, ContinuousClock.now < move.deadline, let window = view.window,
              let card = openCard(move.typing.requestID), card.fields.indices.contains(move.typing.field) else { return stopMovingKeyboard() }
        let field = card.fields[move.typing.field]
        if let editor = window.firstResponder as? NSText, editor.delegate === field {
            move.hasArrived = true
            move.typing.selection = editor.selectedRange
            keyboardMove = move
            return false
        }
        guard field.window === window else { return false }
        let isLost = window.firstResponder == nil || window.firstResponder === window
        guard windowIsKey(window), isLost || !move.hasArrived && keyboardIsWhereTheRebuildLeftIt(window, oldField: move.typing.oldField),
              window.makeFirstResponder(field) else { return stopMovingKeyboard() }
        let length = (field.stringValue as NSString).length, selection = move.typing.selection
        field.currentEditor()?.selectedRange = NSRange(location: min(selection.location, length),
                                                       length: min(selection.length, max(0, length - selection.location)))
        return false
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
        input.slashMenu.commands = ready ? session.commands.filter { $0.name != Self.resumeCommand.name } + [Self.resumeCommand] : []
        input.slashMenu.elsewhere = { [weak self] in ready ? self?.skillsElsewhere() ?? [] : [] }
        input.showMode(session.permissionMode, enabled: ready)
        input.showModels(session.models, current: session.model, enabled: ready)
        if isViewLoaded { showProblem(session.problem) }
        onStatus?()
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
        case .toggleCall(let id): session.toggleCall(id)
        case .tryAgain(let id): session.tryAgain(id)
        case .openFile(let path):
            if let file = model.files.first(where: { $0.path == path }) { model.selection = file } else { model.open(path: path, line: 1) }
            model.keepSelection()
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
