import AppKit

/// Keys that choose a menu item. With Shift the key is what it types then, such as `N` or `}`: that is what AppKit compares with.
struct Shortcut: Equatable {
    static let flags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    let key: String
    let modifiers: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.key = key
        self.modifiers = modifiers.intersection(Self.flags)
    }

    init?(_ event: NSEvent) {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers, key.count == 1 else { return nil }
        self.init(key: key, modifiers: event.modifierFlags)
    }

    /// "1048576 p"
    init?(stored: String) {
        let parts = stored.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let flags = UInt(parts[0]), parts[1].count == 1 else { return nil }
        self.init(key: String(parts[1]), modifiers: NSEvent.ModifierFlags(rawValue: flags))
    }

    var stored: String { "\(modifiers.rawValue) \(key)" }

    private var code: Int { Int(key.unicodeScalars.first?.value ?? 0) }
    private var isFunctionKey: Bool { (NSF1FunctionKey...NSF20FunctionKey).contains(code) }
    var isArrow: Bool { (NSUpArrowFunctionKey...NSRightArrowFunctionKey).contains(code) }

    /// Without one of these keys it would be typed into the code or the chat.
    var isPossible: Bool { isFunctionKey || !modifiers.isDisjoint(with: [.command, .control, .option]) && !["\t", "\u{19}", "\u{1B}"].contains(key) }
    /// A text field or a terminal would take it before the menu.
    var goesFirst: Bool { !modifiers.contains(.command) && !isArrow }

    private static let names: [Int: String] = [NSUpArrowFunctionKey: "\u{2191}", NSDownArrowFunctionKey: "\u{2193}", NSLeftArrowFunctionKey: "\u{2190}", NSRightArrowFunctionKey: "\u{2192}",
                                               0x20: "Space", 0x0D: "\u{21A9}", 0x03: "\u{2305}", 0x7F: "\u{232B}", 0x08: "\u{232B}", NSDeleteFunctionKey: "\u{2326}",
                                               NSHomeFunctionKey: "\u{2196}", NSEndFunctionKey: "\u{2198}", NSPageUpFunctionKey: "\u{21DE}", NSPageDownFunctionKey: "\u{21DF}"]
    /// As it is printed on the key.
    private static let plain = Dictionary(uniqueKeysWithValues: zip("~!@#$%^&*()_+{}|:\"<>?".map(String.init), "`1234567890-=[]\\;',./".map(String.init)))

    /// "⇧⌘N"
    var text: String {
        let marks = [(NSEvent.ModifierFlags.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"), (.command, "\u{2318}")].filter { modifiers.contains($0.0) }.map(\.1).joined()
        let name = isFunctionKey ? "F\(code - NSF1FunctionKey + 1)" : Self.names[code] ?? (modifiers.contains(.shift) ? Self.plain[key] : nil) ?? key.uppercased()
        return marks + name
    }
}

/// All shortcuts of the menus: what they are at first, and what the user made of them.
final class Shortcuts {
    static let shared = Shortcuts()
    static let changed = Notification.Name("VibeDiff.shortcutsChanged")
    private static let storageKey = "VibeDiff.shortcuts"
    /// What every app has stays as it is.
    private static let fixed: Set<String> = ["undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:", "hide:", "hideOtherApplications:", "terminate:", "performMiniaturize:"]

    struct Entry {
        let id: String, title: String, group: String, usual: Shortcut?, isHidden: Bool, isFixed: Bool
        let item: NSMenuItem
    }

    private(set) var entries: [Entry] = []
    private var tips: [(view: () -> NSView?, text: () -> String)] = []
    /// "" for one that has none any more.
    private var own: [String: String] = [:]
    var storage: KeyValueStorage? {
        didSet {
            own = storage?.read(Self.storageKey) as? [String: String] ?? [:]
            apply()
        }
    }

    // MARK: The menus

    func learn(_ menu: NSMenu) {
        entries = []
        var seen: [String: Int] = [:]
        func add(_ item: NSMenuItem, _ group: String) {
            if let inner = item.submenu { return inner.items.forEach { add($0, group.isEmpty ? inner.title : group) } }
            guard let action = item.action else { return }
            let name = NSStringFromSelector(action), base = "\(name)#\(item.tag)", count = seen[base, default: 0]
            seen[base] = count + 1
            entries.append(Entry(id: count == 0 ? base : "\(base)~\(count)", title: item.title.replacing("\u{2026}", with: ""), group: group,
                                 usual: item.keyEquivalent.isEmpty ? nil : Shortcut(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask),
                                 isHidden: item.isHidden, isFixed: Self.fixed.contains(name), item: item))
        }
        menu.items.forEach { add($0, "") }
        apply()
    }

    private func apply() {
        for entry in entries {
            let now = shortcut(of: entry)
            entry.item.keyEquivalent = now?.key ?? ""
            entry.item.keyEquivalentModifierMask = now?.modifiers ?? []
        }
        tips = tips.filter { tip in
            guard let view = tip.view() else { return false }
            view.toolTip = tip.text()
            return true
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Those that can be shown in a list.
    var listed: [Entry] { entries.filter { !$0.isHidden && !$0.isFixed } }
    func entry(_ action: Selector, tag: Int = 0) -> Entry? { entries.first { !$0.isHidden && $0.item.action == action && $0.item.tag == tag } }
    func shortcut(of entry: Entry) -> Shortcut? { own[entry.id].map { Shortcut(stored: $0) } ?? entry.usual }
    func isChanged(_ entry: Entry) -> Bool { own[entry.id] != nil }
    var hasChanges: Bool { !own.isEmpty }

    // MARK: Changing

    /// What has these keys already.
    func user(of shortcut: Shortcut, besides entry: Entry) -> Entry? { entries.first { $0.id != entry.id && self.shortcut(of: $0) == shortcut } }

    /// Whoever had the keys before has none any more.
    func set(_ shortcut: Shortcut?, for entry: Entry) {
        if let shortcut {
            for other in entries where other.id != entry.id && self.shortcut(of: other) == shortcut { own[other.id] = "" }
        }
        own[entry.id] = shortcut == entry.usual ? nil : shortcut?.stored ?? ""
        save()
    }

    func reset(_ entry: Entry) { set(entry.usual, for: entry) }

    func resetAll() {
        own = [:]
        save()
    }

    private func save() {
        storage?.write(own.isEmpty ? nil : own, Self.storageKey)
        apply()
    }

    // MARK: Where they are shown

    /// Every shortcut of an action, as "⌥3, ⇧⌘J"; empty when it has none.
    func text(_ action: Selector, tag: Int = 0) -> String {
        if entries.isEmpty { learn(MainMenu.build(recent: NSMenu())) }
        return entries.filter { !$0.isHidden && $0.item.action == action && $0.item.tag == tag }.compactMap { shortcut(of: $0)?.text }.joined(separator: ", ")
    }

    /// A tooltip that names the shortcut, also after it was changed.
    func tip(_ view: NSView, _ title: String, _ action: Selector, tag: Int = 0) {
        let text = { [weak self] in
            let keys = self?.text(action, tag: tag) ?? ""
            return keys.isEmpty ? title : "\(title) (\(keys))"
        }
        // The latest one counts.
        tips.removeAll { $0.view() == nil || $0.view() === view }
        tips.append(({ [weak view] in view }, text))
        view.toolTip = text()
    }

    /// For keys that a text field or a terminal would take. True when a menu item has them.
    func takesFirst(_ event: NSEvent) -> Bool {
        guard let pressed = Shortcut(event), pressed.goesFirst, pressed.isPossible else { return false }
        return entries.contains { shortcut(of: $0) == pressed }
    }
}

/// Shows a shortcut; after a click it takes the next keys that are pressed.
final class ShortcutField: NSButton {
    private let entry: Shortcuts.Entry
    private var monitor: Any?
    private(set) var isRecording = false { didSet { showKeys() } }
    /// Says something about the last keys, nil when there is nothing to say.
    var onMessage: (String?) -> Void = { _ in }

    init(_ entry: Shortcuts.Entry) {
        self.entry = entry
        super.init(frame: .zero)
        bezelStyle = .push
        font = .systemFont(ofSize: 13)
        target = self
        action = #selector(clicked(_:))
        toolTip = "Click, then press the new keys. \u{232B} takes them away, Esc leaves them as they are."
        setAccessibilityLabel("Shortcut for \(entry.title)")
        widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(shortcutsChanged(_:)), name: Shortcuts.changed, object: nil)
        showKeys()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func shortcutsChanged(_ note: Notification) { showKeys() }

    private func showKeys() {
        title = isRecording ? "Press keys\u{2026}" : Shortcuts.shared.shortcut(of: entry)?.text ?? "None"
        contentTintColor = isRecording ? .controlAccentColor : nil
        setAccessibilityValue(title)
    }

    @objc private func clicked(_ sender: Any?) { isRecording ? stop() : record() }

    private func record() {
        onMessage(nil)
        isRecording = true
        // Before the menu and everything else.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown {
                if !bounds.contains(convert(event.locationInWindow, from: nil)) || event.window !== window { stop() }
                return event
            }
            take(event)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }

    func take(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(Shortcut.flags)
        if event.keyCode == 53, flags.isEmpty { return stop() }
        if event.keyCode == 51, flags.isEmpty {
            Shortcuts.shared.set(nil, for: entry)
            return stop()
        }
        guard let shortcut = Shortcut(event), shortcut.isPossible else {
            onMessage("Use \u{2318}, \u{2325} or \u{2303} with it, or a function key.")
            return NSSound.beep()
        }
        let user = Shortcuts.shared.user(of: shortcut, besides: entry)
        if let user, user.isFixed {
            onMessage("\(shortcut.text) is \u{201C}\(user.title)\u{201D} in every app.")
            return NSSound.beep()
        }
        Shortcuts.shared.set(shortcut, for: entry)
        if let user, !user.isHidden { onMessage("\u{201C}\(user.title)\u{201D} had \(shortcut.text) and has no shortcut now.") }
        stop()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, isRecording { stop() }
    }
}
