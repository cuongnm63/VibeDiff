import AppKit
import VibeDiffCore

/// Chooses what the current branch pulls from, and how. It fetches meanwhile; Return does not have to wait for that.
final class PullSheet: NSViewController {
    private(set) var choices: PullChoices
    private(set) var source: PullSource?
    private(set) var options: Set<PullOption> = []
    /// The path of the submodule that gets it; nil is the repository itself.
    private(set) var place: String?
    private let places: [String?]
    private let name: String
    private let load: (String?) async throws -> PullChoices
    private let fetch: (String?, String) async throws -> Void
    private let count: (String?, PullSource) async throws -> (ahead: Int, behind: Int)?
    /// nil after Cancel.
    var onDone: (PullSource?) -> Void = { _ in }

    let placePopup = NSPopUpButton()
    private let heading = NSTextField(labelWithString: "")
    let remotePopup = NSPopUpButton()
    let branchButton = ChoiceButton()
    let optionsButton = NSPopUpButton(frame: .zero, pullsDown: true)
    let status = NSTextField(wrappingLabelWithString: "")
    let pullButton = NSButton(title: "Pull", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let chosenOptions = NSTextField(labelWithString: "")
    private(set) var dropdown: DropdownPanel?
    private let warning: String
    /// By submodule and remote.
    private var fetches: [[String?]: Task<Void, Error>] = [:]
    private var latest: Task<Void, Error>?
    private var look: Task<Void, Never>?

    init(_ choices: PullChoices, name: String, submodules: [String] = [], warning: String, load: @escaping (String?) async throws -> PullChoices,
         fetch: @escaping (String?, String) async throws -> Void, count: @escaping (String?, PullSource) async throws -> (ahead: Int, behind: Int)?) {
        (self.choices, self.warning, self.load, self.fetch, self.count) = (choices, warning, load, fetch, count)
        (self.name, places) = (name, [nil] + submodules)
        source = choices.usual
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let title = heading, command = NSTextField(labelWithString: "git pull")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        let code = NSFont(name: Theme.codeFont().fontName, size: 13) ?? Theme.codeFont()
        for label in [command, chosenOptions] { label.font = code }
        chosenOptions.lineBreakMode = .byTruncatingTail
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 6

        placePopup.addItems(withTitles: places.map { $0 ?? name })
        placePopup.setAccessibilityLabel("Repository or submodule")
        remotePopup.setAccessibilityLabel("Remote")
        branchButton.setAccessibilityLabel("Branch to pull from")
        branchButton.onOpen = { [weak self] in self?.openBranches(typing: $0) }
        optionsButton.isBordered = false
        optionsButton.menu?.autoenablesItems = false
        optionsButton.addItem(withTitle: "Modify options")
        for option in PullOption.allCases {
            let item = NSMenuItem(title: option.rawValue, action: #selector(toggleOption(_:)), keyEquivalent: "")
            item.subtitle = option.explanation
            item.representedObject = option.rawValue
            item.target = self
            optionsButton.menu?.addItem(item)
        }
        for (control, action) in [(placePopup, #selector(placeChosen(_:))), (remotePopup, #selector(remoteChosen(_:))), (pullButton, #selector(confirm(_:))), (cancelButton, #selector(cancel(_:)))] as [(NSButton, Selector)] {
            control.target = self
            control.action = action
        }
        pullButton.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1B}"

        let place = NSStackView(views: [NSTextField(labelWithString: "Repository"), placePopup, NSView()]), top = NSStackView(views: [title, place])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 12
        place.isHidden = places.count < 2
        let line = NSStackView(views: [command, remotePopup, branchButton]), how = NSStackView(views: [optionsButton, chosenOptions])
        let buttons = NSStackView(views: [NSView(), cancelButton, pullButton]), root = NSView()
        how.spacing = 10
        for view in [branchButton, chosenOptions] as [NSView] {
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        remotePopup.setContentHuggingPriority(.required, for: .horizontal)
        for child in [top, line, how, status, buttons] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
                child.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            ])
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 540),
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            line.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 14),
            how.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 12),
            status.topAnchor.constraint(equalTo: how.bottomAnchor, constant: 12),
            buttons.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 18),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
        showChoices()
    }

    // MARK: Into what

    /// What gets it, in a sentence.
    private var target: String { choices.branch ?? place ?? name }

    private func showChoices() {
        heading.stringValue = "Pull to \(target)" + (choices.branch != nil ? place.map { " in \($0)" } ?? "" : "")
        remotePopup.removeAllItems()
        remotePopup.addItems(withTitles: choices.remotes.map(Self.name))
        source = choices.usual
        // Without a branch it only moves forward, so there is nothing to choose.
        if choices.branch == nil { options = [] }
        optionsButton.isEnabled = choices.branch != nil
        showOptions()
        showSource()
    }

    @objc private func placeChosen(_ sender: Any?) { choose(place: places[placePopup.indexOfSelectedItem]) }

    func choose(place chosen: String?) {
        guard chosen != place else { return }
        placePopup.selectItem(at: places.firstIndex(of: chosen) ?? 0)
        place = chosen
        look?.cancel()
        source = nil
        pullButton.isEnabled = false
        branchButton.isEnabled = false
        say("Loading\u{2026}")
        look = Task { [weak self, load] in
            let found: Result<PullChoices, Error>
            do { found = .success(try await load(chosen)) } catch { found = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            switch found {
            case .success(let new):
                choices = new
                branchButton.isEnabled = true
                showChoices()
                // It lost the keys while it was off, and Return comes through it.
                view.window?.makeFirstResponder(branchButton)
            case .failure(let error): say(ProjectWindowController.message(error))
            }
        }
    }

    private static func name(_ remote: String?) -> String { remote ?? "." }
    private var remote: String? { choices.remotes.indices.contains(remotePopup.indexOfSelectedItem) ? choices.remotes[remotePopup.indexOfSelectedItem] : nil }

    // MARK: Where from

    private func showSource() {
        branchButton.show(source?.name ?? "Choose a branch")
        pullButton.isEnabled = source != nil
        look?.cancel()
        let remote = remote, chosen = source, place = place
        say(chosen == nil && remote == nil ? "" : "Looking for new commits\u{2026}")
        look = Task { [weak self] in
            var failure: String?
            do {
                if let remote { try await self?.fetched(remote) }
                if let new = try await self?.load(place), !Task.isCancelled { self?.choices = new }
            } catch { failure = ProjectWindowController.message(error) }
            guard let self, !Task.isCancelled else { return }
            if let failure { return say(failure) }
            guard let chosen else { return say("\(target) is not on \(Self.name(remote)). Choose the branch to pull from.") }
            let counts = try? await count(place, chosen)
            if !Task.isCancelled { say(Self.news(counts, chosen, into: target, isAtCommit: choices.branch == nil)) }
        }
    }

    private func say(_ text: String) {
        status.stringValue = [text, warning].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func news(_ counts: (ahead: Int, behind: Int)?, _ source: PullSource, into branch: String, isAtCommit: Bool = false) -> String {
        guard let counts else { return "\(source.upstream.name) is not there any more." }
        guard counts.behind > 0 else { return "Nothing new: \(branch) has everything that is in \(source.upstream.name)." }
        if isAtCommit {
            return counts.ahead > 0 ? "\(branch) is on no branch and has \(ProjectWindowController.commits(counts.ahead)) that \(source.upstream.name) lacks. Choose a branch for it first."
                : "\(ProjectWindowController.commits(counts.behind)) to pull. \(branch) is on no branch: it moves forward to \(source.upstream.name)."
        }
        return "\(ProjectWindowController.commits(counts.behind)) to pull" + (counts.ahead > 0 ? ", and \(branch) has \(ProjectWindowController.commits(counts.ahead)) of its own" : "") + "."
    }

    /// Asks each remote once, one after the other: git actions do not run side by side.
    func fetched(_ remote: String) async throws {
        let place = place, key = [place, remote]
        if let known = fetches[key] { return try await known.value }
        let before = latest
        let task = Task { [fetch] in
            _ = await before?.result
            try await fetch(place, remote)
        }
        (fetches[key], latest) = (task, task)
        do { try await task.value } catch {
            fetches[key] = nil
            throw error
        }
    }

    @objc private func remoteChosen(_ sender: Any?) {
        let name = source?.name, there = choices.sources.filter { $0.remote == remote }
        source = there.first { $0.name == name } ?? there.first { $0.name == choices.branch }
        showSource()
    }

    func choose(_ chosen: PullSource) {
        source = chosen
        showSource()
    }

    /// `typing`: what was typed on the button already filters the list.
    func openBranches(typing text: String = "") {
        guard let window = view.window, dropdown?.wasClosedByCurrentEvent != true else { return }
        let there = choices.sources.filter { $0.remote == remote }, dates = RelativeDateTimeFormatter()
        let list = FilterListView(twoLines: false, label: "Branches of \(Self.name(remote))")
        list.emptyText = "No branches"
        list.rows = there.map {
            .init(id: $0.upstream.reference, title: $0.name, trailing: dates.localizedString(for: $0.upstream.date, relativeTo: .now), isCurrent: $0.upstream.reference == source?.upstream.reference)
        }
        let panel = DropdownPanel(list: list, width: max(300, branchButton.bounds.width))
        list.onChoose = { [weak self, weak panel] row in
            panel?.close()
            if let chosen = there.first(where: { $0.upstream.reference == row.id }) { self?.choose(chosen) }
        }
        dropdown = panel
        panel.open(below: branchButton, of: window)
        if !text.isEmpty { list.insertText(text) }
    }

    // MARK: How

    @objc private func toggleOption(_ sender: NSMenuItem) {
        if let option = (sender.representedObject as? String).flatMap(PullOption.init) { toggle(option) }
    }

    func toggle(_ option: PullOption) {
        if options.remove(option) == nil { options.insert(option) }
        showOptions()
    }

    private func showOptions() {
        for item in optionsButton.itemArray {
            guard let option = (item.representedObject as? String).flatMap(PullOption.init) else { continue }
            item.state = options.contains(option) ? .on : .off
            item.isEnabled = options.allSatisfy(option.goes)
        }
        chosenOptions.stringValue = PullOption.allCases.filter(options.contains).map(\.rawValue).joined(separator: " ")
    }

    // MARK: The answer

    @objc private func confirm(_ sender: Any?) { finish(source) }
    @objc private func cancel(_ sender: Any?) { finish(nil) }

    private func finish(_ chosen: PullSource?) {
        look?.cancel()
        dropdown?.close()
        onDone(chosen)
    }
}

extension PullOption {
    var explanation: String {
        switch self {
        case .rebase: "Put your commits on top of what comes"
        case .onlyForward: "Only when you have no commits of your own"
        case .alwaysMerge: "Always make a merge commit"
        case .squash: "Leave everything that comes as one change to commit"
        case .noCommit: "Merge, but let me look before the commit"
        }
    }
}

/// Looks like a popup button, but opens a list that typing filters.
final class ChoiceButton: NSPopUpButton {
    var onOpen: (_ typed: String) -> Void = { _ in }

    func show(_ title: String) {
        removeAllItems()
        addItem(withTitle: title)
        toolTip = title
    }

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { if isEnabled { onOpen("") } }
    override func performClick(_ sender: Any?) { onOpen("") }
    override func accessibilityPerformPress() -> Bool { onOpen(""); return true }
    override func accessibilityPerformShowMenu() -> Bool { onOpen(""); return true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]), let first = event.characters?.unicodeScalars.first else { return super.keyDown(with: event) }
        switch Int(first.value) {
        case NSDownArrowFunctionKey, NSUpArrowFunctionKey, 0x20: onOpen("")
        case NSCarriageReturnCharacter, NSEnterCharacter: window?.defaultButtonCell?.performClick(nil)
        // Function keys, Tab and Esc go on.
        case 0xF700..., 0..<0x20, 0x7F: super.keyDown(with: event)
        default: onOpen(event.characters ?? "")
        }
    }
}
