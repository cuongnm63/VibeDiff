import AppKit
import UniformTypeIdentifiers
import VibeDiffCore

/// The message field: Return sends, Shift-Return adds a line, and Return while an input method composes only commits.
final class ChatInputTextView: PlaceholderTextView {
    var onReturn: (() -> Void)?
    var onTextChange: (() -> Void)?
    /// Returns true when it handled the command (Tab, arrows, Escape), before the text view does.
    var onCommand: ((Selector) -> Bool)?
    /// Pictures pasted, with the names of their files when they were files.
    var onPasteImages: (([(data: Data, name: String?)]) -> Void)?
    /// Tests give it a pasteboard of its own.
    var pasteboard = NSPasteboard.general
    private var commitsOnly = false

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 36 || event.keyCode == 76 else { return super.keyDown(with: event) }
        if hasMarkedText() {
            // The input method takes the key; without one, the newline it becomes is dropped below.
            commitsOnly = true
            super.keyDown(with: event)
            commitsOnly = false
            if hasMarkedText() { unmarkText() }
            return
        }
        if event.modifierFlags.contains(.shift) {
            insertText("\n", replacementRange: selectedRange())
        } else {
            onReturn?()
        }
    }

    override func doCommand(by selector: Selector) {
        if onCommand?(selector) == true { return }
        super.doCommand(by: selector)
    }

    override func insertNewline(_ sender: Any?) {
        if commitsOnly {
            unmarkText()
            return
        }
        super.insertNewline(sender)
    }

    override func didChangeText() {
        super.didChangeText()
        onTextChange?()
    }

    override func paste(_ sender: Any?) {
        let images = onPasteImages == nil ? [] : Self.images(on: pasteboard)
        if !images.isEmpty { return onPasteImages?(images) ?? () }
        if pasteboard == .general { super.paste(sender) } else { readSelection(from: pasteboard) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), onPasteImages != nil, Self.hasImages(on: pasteboard) { return isEditable }
        return super.validateUserInterfaceItem(item)
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]
    /// Larger files are left alone rather than read whole.
    private static let largestFile = 50_000_000

    private static func imageFiles(on board: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]
        return board.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    /// A picture counts unless the source offers its text first, as a document or a spreadsheet does.
    private static func picturesComeFirst(on board: NSPasteboard) -> Bool {
        guard let types = board.pasteboardItems?.first?.types, let picture = types.firstIndex(where: imageTypes.contains) else { return false }
        return types.firstIndex(of: .string).map { picture < $0 } ?? true
    }

    static func hasImages(on board: NSPasteboard) -> Bool {
        !imageFiles(on: board).isEmpty || picturesComeFirst(on: board)
    }

    static func images(on board: NSPasteboard) -> [(data: Data, name: String?)] {
        let files = imageFiles(on: board)
        if !files.isEmpty {
            return files.compactMap { url in
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestFile,
                      let data = try? Data(contentsOf: url) else { return nil }
                return (data, url.lastPathComponent)
            }
        }
        guard picturesComeFirst(on: board) else { return [] }
        return (board.pasteboardItems ?? []).compactMap { item in
            imageTypes.lazy.compactMap { item.data(forType: $0) }.first.map { ($0, nil) }
        }
    }
}

/// The input under the conversation: a field of one to eight lines, the permission mode and model menus, and a button
/// that sends, or stops a running turn. "/" at the start opens the slash command menu, which the owner places above.
final class ChatInputView: NSView {
    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    var onMode: ((PermissionMode) -> Void)?
    /// Commands of the app itself, which need nothing after them.
    var ownCommands: Set<String> = []
    var onModel: ((String) -> Void)?
    var isBusy = false {
        didSet { sendButton.title = isBusy ? "Stop" : "Send" }
    }
    let textView = ChatInputTextView(usingTextLayoutManager: true)
    let sendButton = NSButton(title: "Send", target: nil, action: nil)
    let modeMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let modelMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let slashMenu = SlashCommandMenu()
    /// Below the field: who Claude Code is logged in as, and how much of the plan is used.
    let accountButton = HeaderButton(icon: .symbol("person.crop.circle"), label: "Claude account", fontSize: 11.5, inset: 5)
    let usageButton = UsageButton()
    var onAccount: (() -> Void)?
    var onUsage: (() -> Void)?

    /// The file on screen; it goes along with every message unless it was removed here.
    var openFile: ChatContext? {
        didSet {
            guard openFile != oldValue else { return }
            if openFile?.path != oldValue?.path { leavesOutFile = false }
            showContext()
        }
    }
    private var leavesOutFile = false
    /// Files, code and pictures that were added by hand, for the next message.
    private(set) var attachments: [ChatContext] = []
    /// For the names of pasted pictures, from 1 for each message.
    private var pastedImages = 0
    let chips = ContextChips()
    private var scrollTop: NSLayoutConstraint!

    private let scroll = NSScrollView()
    private let box = InputBox()
    private var heightConstraint: NSLayoutConstraint!
    private static let maxLines = 8
    private static let modeTitles: [(PermissionMode, String)] = [(.ask, "Ask"), (.acceptEdits, "Accept Edits"), (.plan, "Plan"), (.auto, "Auto")]
    /// The text the slash menu was closed on with Escape; it opens again once the text changes.
    private var dismissedText: String?
    /// The model value last chosen here, to tell apart choices that resolve to the same model.
    var chosenModel: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// What was added by hand says more about its file than that it is open.
    var context: [ChatContext] {
        let file = leavesOutFile ? nil : openFile.flatMap { file in attachments.contains { $0.path == file.path } ? nil : file }
        return (file.map { [$0] } ?? []) + attachments
    }

    func add(_ attachment: ChatContext) {
        if !attachments.contains(attachment) { attachments.append(attachment) }
        showContext()
    }

    func clearAttachments() {
        attachments = []
        pastedImages = 0
        showContext()
    }

    /// Pictures that are no picture, or too odd to read, only beep.
    func addImages(_ images: [(data: Data, name: String?)]) {
        var added = 0
        for (data, name) in images {
            guard let image = ChatImage(data: data, name: name ?? "Image \(pastedImages + 1)") else { continue }
            if name == nil { pastedImages += 1 }
            add(.image(image))
            added += 1
        }
        if added < images.count { NSSound.beep() }
    }

    private func remove(_ context: ChatContext) {
        attachments.removeAll { $0 == context }
        switch context {
        // Otherwise it would come back as the open file.
        case .openFile, .file: if context.path == openFile?.path { leavesOutFile = true }
        case .selection, .image: break
        }
        showContext()
    }

    private func showContext() {
        chips.show(context)
        scrollTop.constant = context.isEmpty ? 0 : 4
    }

    func clear() {
        textView.string = ""
        updateHeight()
        updateSlashMenu()
    }

    /// The offered modes; a mode set elsewhere is shown by its name and cannot be chosen.
    func showMode(_ mode: PermissionMode?, enabled: Bool) {
        var entries = Self.modeTitles.map { MenuEntry(title: $0.1, value: $0.0.rawValue) }
        if let mode, !PermissionMode.offered.contains(mode) {
            entries.append(MenuEntry(title: mode.rawValue, value: mode.rawValue, isEnabled: false))
        }
        show(entries, selecting: mode?.rawValue, in: modeMenu)
        modeMenu.isEnabled = enabled
    }

    /// `current` is a resolved model id; until Claude Code names one, a neutral title is shown.
    func showModels(_ models: [ModelChoice], current: String?, enabled: Bool) {
        var entries = models.map { MenuEntry(title: $0.displayName, value: $0.value) }
        let value: String
        if let current {
            let matching = models.filter { $0.resolvedModel == current || $0.value == current }.map(\.value)
            value = matching.first { $0 == chosenModel } ?? matching.first ?? current
            if matching.isEmpty { entries.append(MenuEntry(title: current, value: current, isEnabled: false)) }
        } else {
            entries.append(MenuEntry(title: "Model", value: "", isEnabled: false, isHidden: true))
            value = ""
        }
        show(entries, selecting: value, in: modelMenu)
        modelMenu.isEnabled = enabled && !models.isEmpty
    }

    private struct MenuEntry: Equatable {
        let title: String, value: String
        var isEnabled = true, isHidden = false
    }

    /// Items are made again only when the list differs, so a menu open under the pointer is left alone.
    private func show(_ entries: [MenuEntry], selecting value: String?, in menu: NSPopUpButton) {
        let shown = menu.itemArray.map {
            MenuEntry(title: $0.title, value: $0.representedObject as? String ?? "", isEnabled: $0.isEnabled, isHidden: $0.isHidden)
        }
        if shown != entries {
            menu.removeAllItems()
            for entry in entries {
                let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                item.representedObject = entry.value
                item.isEnabled = entry.isEnabled
                item.isHidden = entry.isHidden
                menu.menu?.addItem(item)
            }
        }
        let index = menu.itemArray.firstIndex { $0.representedObject as? String == value }
        if menu.indexOfSelectedItem != index ?? -1 { menu.selectItem(at: index ?? -1) }
    }

    @objc private func modeChosen(_ sender: Any?) {
        guard let value = modeMenu.selectedItem?.representedObject as? String else { return }
        onMode?(PermissionMode(rawValue: value))
    }

    @objc private func modelChosen(_ sender: Any?) {
        guard let value = modelMenu.selectedItem?.representedObject as? String else { return }
        chosenModel = value
        onModel?(value)
    }

    // MARK: - Slash commands

    /// Open while the whole text is "/" and a word without spaces that some command starts with.
    private func updateSlashMenu() {
        let text = textView.string
        if text != dismissedText { dismissedText = nil }
        guard dismissedText == nil, text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return slashMenu.close() }
        slashMenu.show(String(text.dropFirst()))
    }

    /// Replaces the text as typing would, in its own undo step, so Undo brings back what was typed.
    private func complete(_ command: SlashCommand) {
        // Claude Code would say that it does not know it.
        guard command.account == nil else { return NSSound.beep() }
        if ownCommands.contains(command.name) { onSend?("/\(command.name)"); return }
        textView.breakUndoCoalescing()
        textView.insertText("/\(command.name) ", replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))
        textView.breakUndoCoalescing()
    }

    private func slashCommand(_ selector: Selector) -> Bool {
        guard !slashMenu.isHidden, !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): slashMenu.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): slashMenu.moveSelection(by: -1)
        case #selector(NSResponder.insertTab(_:)):
            if let command = slashMenu.selected { complete(command) }
        case #selector(NSResponder.cancelOperation(_:)):
            dismissedText = textView.string
            slashMenu.close()
        default: return false
        }
        return true
    }

    private func build() {
        textView.placeholder = "Message Claude"
        textView.setUpPlainText(font: ChatTheme.body, color: ChatTheme.text)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.setAccessibilityLabel("Message")
        textView.onReturn = { [weak self] in self?.returnPressed() }
        textView.onTextChange = { [weak self] in
            self?.updateHeight()
            self?.updateSlashMenu()
        }
        textView.onCommand = { [weak self] selector in self?.slashCommand(selector) ?? false }
        textView.onPasteImages = { [weak self] in self?.addImages($0) }
        slashMenu.onChoose = { [weak self] command in self?.complete(command) }

        for (menu, action, label) in [(modeMenu, #selector(modeChosen(_:)), "Permission mode"), (modelMenu, #selector(modelChosen(_:)), "Model")] {
            menu.autoenablesItems = false
            menu.controlSize = .small
            menu.font = ChatTheme.small
            menu.isBordered = false
            menu.target = self
            menu.action = action
            menu.isEnabled = false
            menu.setAccessibilityLabel(label)
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            menu.translatesAutoresizingMaskIntoConstraints = false
        }

        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        sendButton.bezelStyle = .push
        sendButton.target = self
        sendButton.action = #selector(buttonPressed(_:))
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        box.wantsLayer = true
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        chips.onRemove = { [weak self] in self?.remove($0) }
        chips.isHidden = true
        chips.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(chips)
        scrollTop = scroll.topAnchor.constraint(equalTo: chips.bottomAnchor)
        accountButton.toolTip = "The Claude account of this chat; choose another one for the project"
        accountButton.target = self
        accountButton.action = #selector(accountPressed(_:))
        usageButton.target = self
        usageButton.action = #selector(usagePressed(_:))
        for button in [accountButton, usageButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
        }
        box.addSubview(sendButton)
        box.addSubview(modeMenu)
        box.addSubview(modelMenu)
        addSubview(box)
        heightConstraint = scroll.heightAnchor.constraint(equalToConstant: Self.lineHeight + 4)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ChatTheme.margin - 4),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(ChatTheme.margin - 4)),
            box.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            accountButton.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 4),
            accountButton.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            accountButton.heightAnchor.constraint(equalToConstant: 20),
            accountButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            usageButton.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            usageButton.centerYAnchor.constraint(equalTo: accountButton.centerYAnchor),
            usageButton.leadingAnchor.constraint(greaterThanOrEqualTo: accountButton.trailingAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            scrollTop,
            chips.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            chips.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            chips.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            heightConstraint,
            sendButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            sendButton.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            sendButton.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            modeMenu.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            modeMenu.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            modelMenu.leadingAnchor.constraint(equalTo: modeMenu.trailingAnchor, constant: 6),
            modelMenu.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            modelMenu.trailingAnchor.constraint(lessThanOrEqualTo: sendButton.leadingAnchor, constant: -8),
        ])
    }

    override func layout() {
        // What the symbol, the arrow and the margins leave.
        let usage = usageButton.isHidden ? 0 : usageButton.intrinsicContentSize.width + 8
        accountButton.widestName = max(40, bounds.width - 2 * ChatTheme.margin - usage - 60)
        super.layout()
    }

    func showStatus(account: String, usage: PlanUsage?) {
        accountButton.show(account)
        usageButton.show(usage)
        needsLayout = true
    }

    @objc private func accountPressed(_ sender: Any?) { onAccount?() }
    @objc private func usagePressed(_ sender: Any?) { onUsage?() }

    private static var lineHeight: CGFloat { ceil(ChatTheme.body.ascender - ChatTheme.body.descender + ChatTheme.body.leading) }

    private func updateHeight() {
        var height = Self.lineHeight
        if let manager = textView.textLayoutManager {
            manager.ensureLayout(for: manager.documentRange)
            height = max(height, manager.usageBoundsForTextContainer.height)
        }
        heightConstraint.constant = min(height, Self.lineHeight * CGFloat(Self.maxLines)) + 4
        textView.needsDisplay = true
    }

    @objc private func buttonPressed(_ sender: Any?) {
        if isBusy { onStop?() } else { send() }
    }

    /// With the slash menu open, Return completes the command and sends nothing.
    private func returnPressed() {
        if !slashMenu.isHidden, let command = slashMenu.selected { return complete(command) }
        send()
    }

    private func send() {
        let text = textView.string
        let hasImages = attachments.contains { if case .image = $0 { true } else { false } }
        guard hasImages || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // The menu then follows the model Claude Code reports.
        if text == "/model" || text.hasPrefix("/model ") { chosenModel = nil }
        onSend?(text)
    }
}

final class InputBox: NSView {
    var cornerRadius: CGFloat = 10
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.inputBackground.cgColor
        layer?.borderColor = ChatTheme.inputBorder.cgColor
    }
}
