import AppKit
import VibeDiffCore

/// A toolbar button that opens a dropdown: an optional symbol, a name, and an arrow.
final class HeaderButton: NSButton {
    private static let widest: CGFloat = 220
    /// A longer name is cut in the middle.
    var widestName: CGFloat = 130 {
        didSet { if widestName != oldValue { showTitle() } }
    }
    private let fontSize: CGFloat
    private let symbol: String?
    private(set) var name = ""
    private(set) var badge = 0
    /// Right click, or Control and a click.
    var onSecondaryClick: (() -> Void)?

    init(symbol: String?, label: String, fontSize: CGFloat = 13) {
        self.symbol = symbol
        self.fontSize = fontSize
        super.init(frame: .zero)
        bezelStyle = .toolbar
        refusesFirstResponder = true
        // On mouse down, like a menu; this also lets a click on the button of an open dropdown only close it.
        sendAction(on: .leftMouseDown)
        setAccessibilityLabel(label)
        widthAnchor.constraint(lessThanOrEqualToConstant: Self.widest).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The toolbar has a context menu of its own, which a plain `menu` would compete with.
    override func rightMouseDown(with event: NSEvent) {
        if let onSecondaryClick { onSecondaryClick() } else { super.rightMouseDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let onSecondaryClick { onSecondaryClick() } else { super.mouseDown(with: event) }
    }

    /// `badge`: how many of them run; none at 0.
    func show(_ name: String, badge: Int = 0) {
        guard name != self.name || badge != self.badge else { return }
        self.name = name
        self.badge = badge
        showTitle()
        setAccessibilityValue(badge > 0 ? "\(name), \(badge) running" : name)
    }

    private func showTitle() {
        let font = NSFont.systemFont(ofSize: fontSize, weight: symbol == nil ? .semibold : .regular)
        let text = NSMutableAttributedString()
        if let symbol { text.append(Self.image(symbol, 11)); text.append(NSAttributedString(string: " ")) }
        text.append(NSAttributedString(string: shortened(name, font) + " "))
        let arrow = NSMutableAttributedString(attributedString: Self.image("chevron.down", 8))
        arrow.addAttribute(.baselineOffset, value: 1.5, range: NSRange(location: 0, length: arrow.length))
        text.append(arrow)
        text.addAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: text.length))
        attributedTitle = text
        if badge > 0 {
            let attachment = NSTextAttachment()
            attachment.image = CountBadge.image(badge)
            attachment.bounds = NSRect(origin: NSPoint(x: 0, y: -2), size: attachment.image?.size ?? .zero)
            text.insert(NSAttributedString(attachment: attachment), at: 0)
            text.insert(NSAttributedString(string: " "), at: 1)
            attributedTitle = text
        }
    }

    /// The button itself would cut the end, and with it the arrow.
    private func shortened(_ name: String, _ font: NSFont) -> String {
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: font]).width <= widestName }
        if fits(name) { return name }
        var kept = min(name.count, 60)
        while kept > 2, !fits(name.prefix((kept + 1) / 2) + "\u{2026}" + name.suffix(kept / 2)) { kept -= 1 }
        return name.prefix((kept + 1) / 2) + "\u{2026}" + name.suffix(kept / 2)
    }

    private static func image(_ name: String, _ size: CGFloat) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        return NSAttributedString(attachment: attachment)
    }
}

// MARK: Project

extension ProjectWindowController {
    func setUpHeader() {
        projectButton.target = self
        projectButton.action = #selector(switchProject(_:))
        projectButton.show(folder.lastPathComponent)
        projectButton.toolTip = (folder.path as NSString).abbreviatingWithTildeInPath
        branchButton.target = self
        branchButton.action = #selector(switchBranch(_:))
        branchButton.onSecondaryClick = { [weak self] in self?.showBranchMenu() }
        changes.onCommit = { [weak self] in self?.commit($0, $1, pushes: $2) }
        showBranch()
    }

    @objc func switchProject(_ sender: Any?) {
        guard let recent, !closesOpenDropdown(of: projectButton) else { return }
        let list = FilterListView(twoLines: false, label: "Recent projects")
        list.emptyText = "No recent projects"
        let current = RecentProjects.path(folder)
        RecentList.connect(list, to: recent, current: current)
        list.onChoose = { [weak self] row in
            self?.dropdown?.close()
            if row.id != current { self?.onOpenProject(URL(fileURLWithPath: row.id, isDirectory: true)) }
        }
        open(list, below: projectButton, footer: "Open Folder\u{2026}") { [weak self] in self?.onOpenFolder() }
    }

    /// Whether a dropdown was open at this button, or this very click has just closed it.
    func closesOpenDropdown(of button: NSButton) -> Bool {
        guard let dropdown, dropdown.button === button else { self.dropdown?.close(); return false }
        if dropdown.parent != nil { dropdown.close(); return true }
        return dropdown.wasClosedByCurrentEvent
    }

    func open(_ list: FilterListView, below button: NSButton, actions: [MenuAction] = [], footer: String? = nil, onFooter: @escaping () -> Void = {}) {
        guard let window else { return }
        let panel = DropdownPanel(list: list, actions: actions, footer: footer, onFooter: onFooter)
        dropdown = panel
        panel.open(below: button, of: window)
    }
}

/// Fills a list with the recent projects, for the header and the welcome window.
enum RecentList {
    static func connect(_ list: FilterListView, to recent: RecentProjects, current: String? = nil, showsDetails: Bool = false) {
        var missing: Set<String> = []
        let dates = RelativeDateTimeFormatter()
        let show = { [weak list] in
            let entries = recent.entries
            let names = Dictionary(grouping: entries, by: \.name)
            list?.rows = entries.map { entry in
                // Without details only projects of the same name say where they are.
                let detail = showsDetails || names[entry.name, default: []].count > 1 ? entry.shownPath : ""
                return .init(id: entry.path, title: entry.name, detail: detail, toolTip: entry.shownPath,
                      trailing: showsDetails ? entry.openedAt.map { dates.localizedString(for: $0, relativeTo: .now) } ?? "" : "",
                      isCurrent: entry.path == current, isMissing: missing.contains(entry.path))
            }
        }
        list.onRemove = { row in
            recent.remove(row.id)
            show()
        }
        show()
        Task {
            missing = await RecentProjects.missing(recent.entries.map(\.path))
            if !missing.isEmpty { show() }
        }
    }
}
