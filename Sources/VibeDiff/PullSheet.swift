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

    private let heading = NSTextField(labelWithString: "")
    let placeField = SelectField("shippingbox", label: "Repository or submodule")
    let remoteField = SelectField("network", label: "Remote")
    let branchField = SelectField("arrow.triangle.branch", label: "Branch to pull from")
    let chips = Dictionary(uniqueKeysWithValues: PullOption.allCases.map { ($0, OptionChip($0.title, toolTip: "\($0.explanation)\n\($0.rawValue)")) })
    private var optionBox = NSStackView()
    /// What the options mean.
    private let how = NSTextField(wrappingLabelWithString: "")
    private let statusIcon = NSImageView(), spinner = NSProgressIndicator()
    let status = NSTextField(wrappingLabelWithString: "")
    /// The same in git's words.
    let command = NSTextField(labelWithString: "")
    let pullButton = PillButton("Pull")
    private let cancelButton = PillButton("Cancel")
    private var remote: String?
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
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        command.font = NSFont(name: Theme.codeFont().fontName, size: 12) ?? Theme.codeFont()
        command.textColor = .secondaryLabelColor
        command.lineBreakMode = .byTruncatingTail
        command.isSelectable = true
        how.font = .systemFont(ofSize: 12)
        how.textColor = .secondaryLabelColor
        how.maximumNumberOfLines = 3
        status.font = .systemFont(ofSize: 13)
        status.maximumNumberOfLines = 6

        placeField.onOpen = { [weak self] in self?.openPlaces(typing: $0) }
        remoteField.onOpen = { [weak self] in self?.openRemotes(typing: $0) }
        branchField.onOpen = { [weak self] in self?.openBranches(typing: $0) }
        for chip in chips.values {
            chip.target = self
            chip.action = #selector(chipClicked(_:))
        }
        for (button, action) in [(pullButton, #selector(confirm(_:))), (cancelButton, #selector(cancel(_:)))] {
            button.target = self
            button.action = action
        }
        pullButton.fill = Theme.claudeButton
        pullButton.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1B}"

        let place = Self.titled("Repository", placeField), from = NSStackView(views: [Self.titled("Remote", remoteField), Self.titled("Branch", branchField)])
        place.isHidden = places.count < 2
        from.alignment = .top
        from.spacing = 10
        from.distribution = .fill
        from.views[1].setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        (from.views[1] as? NSStackView)?.setHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let options = NSStackView(views: PullOption.allCases.compactMap { chips[$0] })
        options.spacing = 8
        optionBox = Self.column([options, how], spacing: 7)
        let news = NSBox()
        news.boxType = .custom
        news.cornerRadius = 8
        news.borderWidth = 0
        news.fillColor = Theme.field
        news.contentViewMargins = .zero
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let content = news.contentView!
        for view in [spinner, statusIcon, status] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let buttons = NSStackView(views: [command, NSView(), cancelButton, pullButton])
        buttons.spacing = 10
        for view in [branchField, placeField, command, status] as [NSView] {
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(2), for: .horizontal)
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        remoteField.setContentHuggingPriority(.required, for: .horizontal)
        let all = Self.column([heading, place, from, optionBox, news, buttons], spacing: 16), root = NSBox()
        root.boxType = .custom
        root.borderWidth = 0
        root.fillColor = Theme.background
        root.contentViewMargins = .zero
        all.translatesAutoresizingMaskIntoConstraints = false
        root.contentView!.addSubview(all)
        NSLayoutConstraint.activate([
            all.widthAnchor.constraint(equalToConstant: 540),
            all.topAnchor.constraint(equalTo: root.contentView!.topAnchor, constant: 20),
            all.leadingAnchor.constraint(equalTo: root.contentView!.leadingAnchor, constant: 20),
            all.trailingAnchor.constraint(equalTo: root.contentView!.trailingAnchor, constant: -20),
            all.bottomAnchor.constraint(equalTo: root.contentView!.bottomAnchor, constant: -18),
            remoteField.widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
            remoteField.widthAnchor.constraint(lessThanOrEqualToConstant: 200),
            statusIcon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 11),
            statusIcon.widthAnchor.constraint(equalToConstant: 18),
            statusIcon.centerYAnchor.constraint(equalTo: status.topAnchor, constant: 8),
            spinner.centerXAnchor.constraint(equalTo: statusIcon.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: statusIcon.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: statusIcon.trailingAnchor, constant: 8),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            status.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        view = root
        showChoices()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // A button without the system's border does not become it by its key alone.
        view.window?.defaultButtonCell = pullButton.cell as? NSButtonCell
    }

    /// Each as wide as the column.
    private static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private static func titled(_ title: String, _ field: SelectField) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        return column([label, field], spacing: 5)
    }

    // MARK: Into what

    /// What gets it, in a sentence.
    private var target: String { choices.branch ?? place ?? name }

    private func showChoices() {
        heading.stringValue = "Pull to \(target)" + (choices.branch != nil ? place.map { " in \($0)" } ?? "" : "")
        placeField.show(place ?? name)
        remote = choices.remotes.first ?? nil
        source = choices.usual
        // Without a branch it only moves forward, so there is nothing to choose.
        if choices.branch == nil { options = [] }
        optionBox.isHidden = choices.branch == nil
        showOptions()
        showSource()
    }

    func choose(place chosen: String?) {
        guard chosen != place else { return }
        placeField.show(chosen ?? name)
        place = chosen
        look?.cancel()
        source = nil
        pullButton.isEnabled = false
        for field in [remoteField, branchField] { field.isEnabled = false }
        say("Loading\u{2026}", .looking)
        look = Task { [weak self, load] in
            let found: Result<PullChoices, Error>
            do { found = .success(try await load(chosen)) } catch { found = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            switch found {
            case .success(let new):
                choices = new
                for field in [remoteField, branchField] { field.isEnabled = true }
                showChoices()
                // It lost the keys while it was off, and Return comes through it.
                view.window?.makeFirstResponder(branchField)
            case .failure(let error): say(ProjectWindowController.message(error), .problem)
            }
        }
    }

    private static func name(_ remote: String?) -> String { remote ?? "." }

    // MARK: Where from

    private func showSource() {
        remoteField.show(Self.name(remote))
        branchField.show(source?.name ?? "Choose a branch", isEmpty: source == nil)
        showCommand()
        pullButton.isEnabled = source != nil
        look?.cancel()
        let remote = remote, chosen = source, place = place
        say("Looking for new commits\u{2026}", .looking)
        look = Task { [weak self] in
            var failure: String?
            do {
                if let remote { try await self?.fetched(remote) }
                if let new = try await self?.load(place), !Task.isCancelled { self?.choices = new }
            } catch { failure = ProjectWindowController.message(error) }
            guard let self, !Task.isCancelled else { return }
            if let failure { return say(failure, .problem) }
            guard let chosen else { return say("\(target) is not on \(Self.name(remote)). Choose the branch to pull from.", .problem) }
            let counts = try? await count(place, chosen)
            if !Task.isCancelled {
                say(Self.news(counts, chosen, into: target, isAtCommit: choices.branch == nil), counts.map { $0.behind > 0 ? .news : .nothing } ?? .problem)
            }
        }
    }

    private enum Mood { case looking, news, nothing, problem }

    private func say(_ text: String, _ mood: Mood) {
        status.stringValue = [text, warning].filter { !$0.isEmpty }.joined(separator: "\n\n")
        statusIcon.image = switch mood {
        case .looking: nil
        case .news: QuietButton.symbol("arrow.down.circle", 15, Theme.news, weight: .semibold)
        case .nothing: QuietButton.symbol("checkmark.circle", 15, Theme.addedMark, weight: .semibold)
        case .problem: QuietButton.symbol("exclamationmark.triangle", 14, Theme.news, weight: .semibold)
        }
        if mood == .looking { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        status.textColor = mood == .looking ? .secondaryLabelColor : .labelColor
        fit()
    }

    /// The window grows with its content by itself, but does not get smaller again.
    private func fit() {
        guard let window = view.window else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        if size.height < view.bounds.height { window.setContentSize(size) }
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

    func choose(remote chosen: String?) {
        guard chosen != remote else { return }
        remote = chosen
        let name = source?.name, there = choices.sources.filter { $0.remote == remote }
        source = there.first { $0.name == name } ?? there.first { $0.name == choices.branch }
        showSource()
    }

    func choose(_ chosen: PullSource) {
        source = chosen
        showSource()
    }

    /// `typing`: what was typed on the field already filters the list.
    private func open(_ rows: [FilterListView.Row], below field: SelectField, hint: String = "", typing text: String, then choose: @escaping (_ index: Int) -> Void) {
        guard let window = view.window, !(dropdown?.button === field && dropdown?.wasClosedByCurrentEvent == true) else { return }
        let list = FilterListView(twoLines: false, label: field.accessibilityLabel() ?? "")
        list.startsAtCurrent = true
        list.emptyText = "No branches"
        list.hint = hint
        list.rows = rows
        let panel = DropdownPanel(list: list, width: field.bounds.width)
        list.onChoose = { [weak panel] row in
            panel?.close()
            if let index = rows.firstIndex(where: { $0.id == row.id }) { choose(index) }
        }
        panel.onClose = { [weak field] in field?.isOpen = false }
        dropdown = panel
        field.isOpen = true
        panel.open(below: field, of: window)
        if !text.isEmpty { list.insertText(text) }
    }

    func openPlaces(typing text: String = "") {
        open(places.enumerated().map { index, path in .init(id: "\(index)", title: path ?? name, trailing: path == nil ? "" : "Submodule", isCurrent: path == place, symbol: "shippingbox") },
             below: placeField, typing: text) { [weak self] in if let self { choose(place: places[$0]) } }
    }

    func openRemotes(typing text: String = "") {
        let remotes = choices.remotes
        open(remotes.enumerated().map { index, remote in .init(id: "\(index)", title: Self.name(remote), trailing: remote == nil ? "This repository" : "", isCurrent: remote == self.remote, symbol: "network") },
             below: remoteField, typing: text) { [weak self] in self?.choose(remote: remotes[$0]) }
    }

    func openBranches(typing text: String = "") {
        let there = choices.sources.filter { $0.remote == remote }, dates = RelativeDateTimeFormatter()
        open(there.map {
            .init(id: $0.upstream.reference, title: $0.name, trailing: dates.localizedString(for: $0.upstream.date, relativeTo: .now),
                  isCurrent: $0.upstream.reference == source?.upstream.reference, symbol: "arrow.triangle.branch")
        }, below: branchField, hint: "Type to find a branch", typing: text) { [weak self] in self?.choose(there[$0]) }
    }

    // MARK: How

    @objc private func chipClicked(_ sender: OptionChip) {
        if let option = chips.first(where: { $0.value === sender })?.key { toggle(option) }
    }

    func toggle(_ option: PullOption) {
        if options.remove(option) == nil { options.insert(option) }
        showOptions()
    }

    private var chosenOptions: [PullOption] { PullOption.allCases.filter(options.contains) }

    private func showOptions() {
        for (option, chip) in chips {
            chip.state = options.contains(option) ? .on : .off
            chip.isEnabled = options.allSatisfy(option.goes)
        }
        how.stringValue = options.isEmpty ? "When both sides have new commits, it asks whether to merge or to rebase." : chosenOptions.map { $0.explanation + "." }.joined(separator: " ")
        showCommand()
    }

    private func showCommand() {
        command.stringValue = (["git pull"] + chosenOptions.map(\.rawValue) + [Self.name(remote)] + [source?.name].compactMap(\.self)).joined(separator: " ")
        command.toolTip = command.stringValue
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
    var title: String {
        switch self {
        case .rebase: "Rebase"
        case .onlyForward: "Fast-forward only"
        case .alwaysMerge: "Always merge"
        case .squash: "Squash"
        case .noCommit: "Don\u{2019}t commit"
        }
    }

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
