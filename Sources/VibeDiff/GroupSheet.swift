import AppKit

/// Makes a group of projects, or changes one: its name, and a box at each project that is in it.
final class GroupSheet: NSViewController, NSTextFieldDelegate {
    private let recent: RecentProjects
    /// nil for a new one.
    private let group: String?
    private(set) var checked: Set<String>
    let nameField = NSTextField()
    let list = TreeListView(label: "Projects of the group")
    let addButton = NSButton(title: "Add Folder\u{2026}", target: nil, action: nil)
    let confirmButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    /// True when something was changed.
    var onDone: (Bool) -> Void = { _ in }
    var chooseFolders: (NSWindow, @escaping ([URL]) -> Void) -> Void = { window, done in
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { if $0 == .OK { done(panel.urls) } }
    }

    init(_ group: String?, checking paths: Set<String> = [], in recent: RecentProjects) {
        self.group = group
        self.recent = recent
        checked = paths.union(recent.groups.filter { $0.value == group }.keys)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `done`: after it was changed.
    static func open(_ group: String?, checking paths: Set<String> = [], in recent: RecentProjects, over window: NSWindow?, then done: @escaping () -> Void) {
        guard let window, window.attachedSheet == nil else { return NSSound.beep() }
        let content = GroupSheet(group, checking: paths, in: recent), sheet = NSWindow(contentViewController: content)
        sheet.styleMask = [.titled, .resizable]
        sheet.minSize = NSSize(width: 360, height: 280)
        sheet.setContentSize(NSSize(width: 460, height: 400))
        content.onDone = { [weak window, weak sheet] changed in
            if let sheet { window?.endSheet(sheet) }
            if changed { done() }
        }
        window.beginSheet(sheet)
        sheet.makeFirstResponder(content.nameField)
    }

    override func loadView() {
        let title = NSTextField(labelWithString: group.map { "Edit \u{201C}\($0)\u{201D}" } ?? "New Group")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        nameField.placeholderString = "Name, such as Work"
        nameField.stringValue = group ?? ""
        nameField.delegate = self
        nameField.setAccessibilityLabel("Name of the group")
        for (button, action) in [(addButton, #selector(addFolder(_:))), (confirmButton, #selector(confirm(_:))), (cancelButton, #selector(cancel(_:)))] {
            button.target = self
            button.action = action
        }
        addButton.toolTip = "Choose folders that are not in the list yet"
        confirmButton.title = group == nil ? "Create" : "Save"
        confirmButton.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1B}"
        list.onCheck = { [weak self] in self?.toggle($0) }
        list.onOpen = { [weak self] in self?.toggle($0.id) }
        list.onReturn = { [weak self] in self?.confirm(nil) }
        let buttons = NSStackView(views: [addButton, NSView(), cancelButton, confirmButton]), line = NSBox(), root = NSView()
        line.boxType = .separator
        for child in [title, nameField, line, list, buttons] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            nameField.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            nameField.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            nameField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            line.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 12),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            list.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4),
            list.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        view = root
        show()
    }

    private var name: String { nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Chosen here, and only kept if the group is.
    private var added: [RecentProjects.Entry] = []

    private func show() {
        let groups = recent.groups
        list.show((added + recent.entries).map { entry in
            let other = groups[entry.path].flatMap { $0 == group ? nil : "in \u{201C}\($0)\u{201D}" }
            return TreeRow(id: entry.path, name: entry.name, trailing: [other, entry.shownPath].compactMap(\.self).joined(separator: "  \u{00B7}  "), toolTip: entry.shownPath,
                           check: checked.contains(entry.path) ? .on : .off, checkLabel: "Group")
        })
        // A group without projects is none.
        confirmButton.isEnabled = !name.isEmpty && !checked.isEmpty
        confirmButton.toolTip = name.isEmpty ? "The group needs a name" : checked.isEmpty ? "Check at least one project" : nil
    }

    private func toggle(_ path: String) {
        if checked.remove(path) == nil { checked.insert(path) }
        show()
    }

    func controlTextDidChange(_ notification: Notification) { show() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): confirm(nil)
        case #selector(NSResponder.cancelOperation(_:)): cancel(nil)
        default: return false
        }
        return true
    }

    @objc private func addFolder(_ sender: Any?) {
        guard let window = view.window else { return }
        chooseFolders(window) { [weak self] urls in
            guard let self else { return }
            for path in urls.map(RecentProjects.path) {
                if !(added + recent.entries).contains(where: { $0.path == path }) { added.insert(.init(path: path, openedAt: nil), at: 0) }
                checked.insert(path)
            }
            show()
        }
    }

    @objc private func cancel(_ sender: Any?) { onDone(false) }

    @objc private func confirm(_ sender: Any?) {
        guard confirmButton.isEnabled else { return NSSound.beep() }
        recent.add(added.filter { checked.contains($0.path) })
        if let group { recent.renameGroup(group, to: nil) }
        for path in checked { recent.setGroup(name, of: path) }
        onDone(true)
    }
}
