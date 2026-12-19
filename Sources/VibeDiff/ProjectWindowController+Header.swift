import AppKit
import VibeDiffCore

/// A toolbar button that opens a dropdown: an optional symbol, a name, and an arrow.
final class HeaderButton: NSButton {
    private static let widest: CGFloat = 220
    private static let widestName: CGFloat = 130
    private let symbol: String?
    private(set) var name = ""
    private(set) var badge = 0

    init(symbol: String?, label: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        bezelStyle = .toolbar
        refusesFirstResponder = true
        // On mouse down, like a menu; this also lets a click on the button of an open dropdown only close it.
        sendAction(on: .leftMouseDown)
        setAccessibilityLabel(label)
        widthAnchor.constraint(lessThanOrEqualToConstant: Self.widest).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `badge`: how many of them run; none at 0.
    func show(_ name: String, badge: Int = 0) {
        guard name != self.name || badge != self.badge else { return }
        self.name = name
        self.badge = badge
        let font = NSFont.systemFont(ofSize: 13, weight: symbol == nil ? .semibold : .regular)
        let text = NSMutableAttributedString()
        if let symbol { text.append(Self.image(symbol, 11)); text.append(NSAttributedString(string: " ")) }
        text.append(NSAttributedString(string: Self.shortened(name, font) + " "))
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
        setAccessibilityValue(badge > 0 ? "\(name), \(badge) running" : name)
    }

    /// The button itself would cut the end, and with it the arrow.
    static func shortened(_ name: String, _ font: NSFont) -> String {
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

// MARK: Project and branch

extension ProjectWindowController {
    func setUpHeader() {
        projectButton.target = self
        projectButton.action = #selector(switchProject(_:))
        projectButton.show(folder.lastPathComponent)
        projectButton.toolTip = (folder.path as NSString).abbreviatingWithTildeInPath
        branchButton.target = self
        branchButton.action = #selector(switchBranch(_:))
        showHeader()
    }

    func showHeader() {
        let head = model.head
        if let head { branchButton.show(head.title) }
        branchButton.isEnabled = model.activity == nil
        branchButton.toolTip = switch head {
        case .branch(let name): name
        case .detached(let commit): "No branch, at commit \(commit)"
        case nil: nil
        }
        let item = window?.toolbar?.items.first { $0.view === branchButton }
        if item?.isHidden != (head == nil) { item?.isHidden = head == nil }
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

    @objc func switchBranch(_ sender: Any?) {
        guard let head = model.head, model.activity == nil, !closesOpenDropdown(of: branchButton) else { return }
        let list = FilterListView(twoLines: false, label: "Branches")
        list.emptyText = "Loading\u{2026}"
        var branches: [Branch] = []
        list.onChoose = { [weak self] row in
            self?.dropdown?.close()
            if !row.isCurrent, let branch = branches.first(where: { $0.reference == row.id }) { self?.askAndSwitch(to: branch) }
        }
        Task { [weak self, weak list] in
            do {
                branches = try await self?.model.branches() ?? []
                list?.emptyText = "No branches yet"
            } catch {
                list?.emptyText = (error as? GitError)?.message ?? error.localizedDescription
            }
            let dates = RelativeDateTimeFormatter()
            list?.rows = branches.map { branch in
                .init(id: branch.reference, title: branch.name, trailing: dates.localizedString(for: branch.date, relativeTo: .now),
                      isCurrent: !branch.isRemote && head == .branch(branch.name))
            }
        }
        open(list, below: branchButton)
    }

    /// Whether a dropdown was open at this button, or this very click has just closed it.
    func closesOpenDropdown(of button: NSButton) -> Bool {
        guard let dropdown, dropdown.button === button else { self.dropdown?.close(); return false }
        if dropdown.parent != nil { dropdown.close(); return true }
        return dropdown.wasClosedByCurrentEvent
    }

    func open(_ list: FilterListView, below button: NSButton, footer: String? = nil, onFooter: @escaping () -> Void = {}) {
        guard let window else { return }
        let panel = DropdownPanel(list: list, footer: footer, onFooter: onFooter)
        dropdown = panel
        panel.open(below: button, of: window)
    }

    private func askAndSwitch(to branch: Branch) {
        guard let window, window.attachedSheet == nil else { return }
        guard hasRunningCommand else { return switchNow(to: branch) }
        let alert = NSAlert()
        alert.messageText = "Switch to \u{201C}\(branch.name)\u{201D} now?"
        alert.informativeText = (isChatBusy ? "Claude is still working" : "A command is still running in the terminal")
            + " in this folder. Switching changes the files under it."
        alert.addButton(withTitle: "Switch")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.switchNow(to: branch) }
        }
    }

    private func switchNow(to branch: Branch) {
        Task {
            do {
                switch try await model.switchTo(branch) {
                case .hookFailed(let detail):
                    report("Switched to \u{201C}\(branch.name)\u{201D}, but a git hook failed", detail)
                case .leftCommits(let count, let commit):
                    report("\(count) \(count == 1 ? "commit is" : "commits are") on no branch now",
                           "You were at commit \(commit) without a branch. To keep it, run this in the terminal:\n\ngit branch new-name \(commit)")
                case nil: break
                }
            } catch {
                report("Could not switch to \u{201C}\(branch.name)\u{201D}", (error as? GitError)?.message ?? error.localizedDescription)
            }
        }
    }

    private func report(_ title: String, _ detail: String) {
        guard let window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = title
        // Git lists every file in the way; a thousand of them would push the button off the screen.
        let lines = detail.split(separator: "\n", omittingEmptySubsequences: false)
        alert.informativeText = lines.prefix(15).joined(separator: "\n") + (lines.count > 15 ? "\n\u{2026}" : "")
        alert.beginSheetModal(for: window)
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
