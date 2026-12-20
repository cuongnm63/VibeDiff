import AppKit
import VibeDiffCore

/// The right pane: a tab per conversation, each with a Claude Code of its own, which starts when the tab is first shown in an open pane.
final class RightPaneViewController: NSViewController {
    /// With this account, or that of the project.
    private let makeChat: (ClaudeAccount?) -> ChatViewController
    private(set) var chats: [ChatViewController] = []
    private(set) var current: ChatViewController
    private var titles: [ObjectIdentifier: String] = [:]
    var onShowTerminal: () -> Void = {}
    var onLogIn: (ClaudeAccount?) -> Void = { _ in }
    /// The file in the middle of the window.
    var openFile: ChatContext? { didSet { if openFile != oldValue { chats.forEach { $0.input.openFile = openFile } } } }
    var onAccount: () -> Void = {}
    var onUsage: () -> Void = {}
    /// A chat came, went or does something else.
    var onChange: () -> Void = {}
    let bar = TabBar(addTitle: "New Chat", label: "Chats")
    private let container = NSView()
    /// Set by the first start, so layout during the window's setup starts nothing.
    private var starts = false

    init(makeChat: @escaping (ClaudeAccount?) -> ChatViewController) {
        self.makeChat = makeChat
        current = makeChat(nil)
        super.init(nibName: nil, bundle: nil)
        add(current)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func add(_ chat: ChatViewController) {
        chats.append(chat)
        chat.input.openFile = openFile
        chat.onStatus = { [weak self] in self?.showTabs() }
        chat.onShowTerminal = { [weak self] in self?.onShowTerminal() }
        chat.input.onAccount = { [weak self] in self?.onAccount() }
        chat.input.onUsage = { [weak self] in self?.onUsage() }
        chat.onResume = { [weak self, weak chat] in if let self, let chat { resume($0, from: chat) } }
        chat.onLogIn = { [weak self, weak chat] in self?.onLogIn(chat?.account) }
    }

    override func loadView() {
        let root = NSView()
        bar.onAdd = { [weak self] in self?.newChat() }
        bar.onChoose = { [weak self] id in
            guard let self, let chat = chats.first(where: { ObjectIdentifier($0) == id }) else { return }
            show(chat)
            focus()
        }
        bar.onClose = { [weak self] id in
            if let self, let chat = chats.first(where: { ObjectIdentifier($0) == id }) { askAndClose(chat) }
        }
        // Where Claude works stays.
        bar.onCloseOthers = { [weak self] id in
            guard let self, let chat = chats.first(where: { ObjectIdentifier($0) == id }) else { return }
            for other in chats where other !== chat && !other.isBusy { close(other) }
            show(chat)
        }
        for view in [bar, container] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: bar.bottomAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        showTabs()
        showOnly(current, in: container)
    }

    // MARK: Tabs

    /// A new conversation next to the others, with the keyboard; or the project's last one.
    @discardableResult
    func newChat(continuingLast: Bool = false) -> ChatViewController {
        let chat = makeChat(nil)
        add(chat)
        // Before it is shown, which would start a new conversation first.
        if continuingLast { chat.session.continueLast() }
        show(chat)
        focus()
        return chat
    }

    /// In this chat while it has no messages; else in a tab of its own, or the one that has it.
    private func resume(_ conversation: EarlierConversation, from chat: ChatViewController) {
        if let open = chats.first(where: { $0.session.hasConversation && $0.session.sessionID == conversation.id }) {
            show(open)
        } else if chat.session.isOpenElsewhere(conversation) {
            tell("\u{201C}\(conversation.title.prefix(60))\u{201D} is open in another window.", "Two chats cannot continue the same conversation.")
        } else if !chat.session.resume(conversation) {
            let new = makeChat(chat.account)
            add(new)
            // Before it is shown, which would start a new conversation first.
            new.session.resume(conversation)
            show(new)
        }
        focus()
    }

    private func tell(_ title: String, _ text: String) {
        guard let window = view.window, window.attachedSheet == nil else { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    func show(_ chat: ChatViewController) {
        current = chat
        if isViewLoaded { showOnly(chat, in: container) }
        showTabs()
        if starts { startShown() }
    }

    func step(_ offset: Int) {
        guard chats.count > 1, let index = chats.firstIndex(where: { $0 === current }) else { return }
        show(chats[(index + offset + chats.count) % chats.count])
        focus()
    }

    private func askAndClose(_ chat: ChatViewController) {
        guard chat.isBusy else { return close(chat) }
        askToClose(title(chat), "Claude is still working in it. Closing the chat stops it.") { [weak self] in self?.close(chat) }
    }

    /// False when there is only one, without a conversation: a new one would take its place.
    func closeShown() -> Bool {
        if chats.count == 1, !current.session.hasConversation, !current.isBusy { return false }
        askAndClose(current)
        return true
    }

    /// The neighbour takes its place; the last one is replaced by a new chat.
    private func close(_ chat: ChatViewController) {
        guard let index = chats.firstIndex(where: { $0 === chat }) else { return }
        let hadFocus = hasFocus
        chats.remove(at: index)
        titles[ObjectIdentifier(chat)] = nil
        chat.onStatus = nil
        ProcessTeardown.finishLater(Self.teardown(chat))
        if chats.isEmpty { add(makeChat(nil)) }
        if current === chat { show(chats[min(index, chats.count - 1)]) } else { showTabs() }
        drop(chat)
        if hadFocus { focus() }
    }

    /// Chats without a conversation change to the project's account; what was typed in them stays.
    func updateAccounts(_ all: [ClaudeAccount], project: ClaudeAccount?) {
        let hadFocus = hasFocus
        for (index, old) in chats.enumerated() {
            if let renamed = all.first(where: { $0.id == old.account?.id }) { old.account = renamed }
            guard old.account?.id != project?.id, !old.session.hasConversation, !old.isBusy else { continue }
            let chat = makeChat(nil)
            add(chat)
            chats.removeLast()
            chats[index] = chat
            old.input.attachments.forEach(chat.input.add)
            chat.input.textView.insertText(old.input.textView.string, replacementRange: NSRange(location: 0, length: 0))
            old.onStatus = nil
            ProcessTeardown.finishLater(Self.teardown(old))
            if current === old { show(chat) }
            drop(old)
        }
        showTabs()
        if hadFocus { focus() }
    }

    private func title(_ chat: ChatViewController) -> String {
        let id = ObjectIdentifier(chat)
        if let known = titles[id] { return known }
        guard let first = chat.session.resumedTitle ?? chat.session.firstMessage else { return "New Chat" }
        let words = first.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = words.count > 40 ? words.prefix(40) + "\u{2026}" : words
        titles[id] = title.isEmpty ? nil : title
        return title.isEmpty ? "New Chat" : title
    }

    private func showTabs() {
        guard isViewLoaded else { return }
        onChange()
        bar.show(chats.map { chat in
            let status: TabBar.Status = chat.session.problem != nil ? .failed : chat.session.hasOpenCard ? .waiting : chat.session.isBusy ? .active : .none
            return .init(id: ObjectIdentifier(chat), title: title(chat), status: status)
        }, shown: ObjectIdentifier(current))
    }

    func focus() { current.focus() }
    var hasFocus: Bool { current.hasFocus }
    var isBusy: Bool { chats.contains(where: \.isBusy) }

    /// Starts the shown chat once the pane is open.
    func startShown() {
        starts = true
        if isViewLoaded, view.window != nil, !view.isHiddenOrHasHiddenAncestor { current.startIfNeeded() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if starts { startShown() }
    }

    /// Ends every Claude Code and what earlier processes left running: interrupt and end of input now, SIGTERM to what is left after 2 seconds.
    func shutdown() -> [ProcessTeardown] { chats.flatMap(Self.teardown) }

    private static func teardown(_ chat: ChatViewController) -> [ProcessTeardown] {
        // Groups alone: a process's own id may already belong to another process once it was reaped.
        chat.session.shutdown().map { ProcessTeardown(shell: 0, group: $0, signal: SIGTERM, patience: 2) }
    }
}
