import AppKit
import VibeDiffCore

/// One pull request, as in Linear: its state, the title, who and what, the description, the files and what was said, with the answer below.
/// It is drawn again part by part, so that a new comment moves nothing above it.
final class PullRequestViewController: NSViewController {
    private static let width: CGFloat = 760
    private static let shownFiles = 300

    let id: PullRequestID
    /// What the list knows, until the rest is there.
    private let summary: PullRequest?
    private let monitor: ReviewMonitor
    private(set) var details: PullRequestDetails?
    /// The commit that the user saw first, or said to have seen.
    private(set) var seenCommit: String?
    private var shownState: State?
    private var shownFiles: ReviewMonitor.Files?

    private struct State: Equatable { let details: PullRequestDetails?, problem: String?, isNew: Bool }

    let stateBar = NSStackView()
    let titleField = TextBlock(NSAttributedString())
    let facts = FlowView(gap: NSSize(width: 28, height: 12))
    let newCommits = NSStackView()
    let body = NSStackView()
    let fileList = NSStackView()
    let activity = NSStackView()
    let composer = ReviewComposer()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()

    /// With the line of a comment, from 1.
    var onOpenFile: (_ file: ChangedFile, _ line: Int?) -> Void = { _, _ in }
    var onSend: (ReviewAnswer, _ text: String, PullRequestDetails) -> Void = { _, _, _ in }

    init(id: PullRequestID, summary: PullRequest?, monitor: ReviewMonitor) {
        self.id = id
        self.summary = summary
        self.monitor = monitor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var shown: PullRequest? { details?.summary ?? summary }
    var tabTitle: String { shown?.title ?? id.label }
    var toolTip: String { "\(tabTitle)\n\(id.repository) \(id.label)" }

    override func loadView() {
        let root = ReviewBackground(), content = FlippedView()
        for stack in [body, fileList, activity] {
            stack.orientation = .vertical
            stack.alignment = .leading
        }
        body.spacing = 8
        fileList.spacing = 0
        activity.spacing = 18
        stateBar.spacing = 8
        stateBar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8)
        newCommits.spacing = 10
        newCommits.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8)
        titleField.font = .systemFont(ofSize: 20, weight: .semibold)
        messageLabel.textColor = .secondaryLabelColor
        let stateCard = CardView(stateBar), newCard = CardView(newCommits)
        let column = NSStackView(views: [stateCard, newCard, titleField, facts, messageLabel, body, fileList, activity])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 18
        column.setCustomSpacing(26, after: body)
        column.setCustomSpacing(26, after: fileList)
        content.addSubview(column)
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        composer.onSend = { [weak self] answer in
            guard let self, let details, !composer.isSending else { return }
            onSend(answer, composer.text, details)
        }
        composer.onTextChange = { [weak self] in if let self { monitor.drafts[id] = $0.isEmpty ? nil : $0 } }
        let separator = SeparatorLine()
        for view in [scroll, separator, composer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [content, column] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false }
        func centered(_ view: NSView, in outer: NSView) -> [NSLayoutConstraint] {
            let wide = view.widthAnchor.constraint(equalToConstant: Self.width)
            // Below the holding priority of the panes beside it (260), which it would push together.
            wide.priority = NSLayoutConstraint.Priority(255)
            return [wide, view.centerXAnchor.constraint(equalTo: outer.centerXAnchor), view.widthAnchor.constraint(lessThanOrEqualTo: outer.widthAnchor, constant: -48)]
        }
        NSLayoutConstraint.activate(centered(column, in: content) + centered(composer, in: root) + [
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            composer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            composer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -28),
        ] + [stateCard, newCard, titleField, facts, messageLabel, body, fileList, activity].map { $0.widthAnchor.constraint(equalTo: column.widthAnchor) })
        view = root
        if let draft = monitor.drafts[id] { composer.textView.string = draft }
        update()
    }

    func focus() { view.window?.makeFirstResponder(composer.textView.isEditable ? composer.textView : view) }

    /// Takes what the monitor knows now.
    func update() {
        guard isViewLoaded else { return }
        details = monitor.details[id]
        if seenCommit == nil { seenCommit = details?.headCommit }
        let state = State(details: details, problem: monitor.failures[id]?.text, isNew: details.map { $0.headCommit != seenCommit } ?? false)
        if state != shownState {
            let before = shownState
            shownState = state
            show(state, before: before)
        }
        // Those of an earlier commit would be opened as if they were the latest.
        let files = monitor.files[id].flatMap { $0.commit == details?.headCommit ? $0 : nil }
        if files != shownFiles || fileList.arrangedSubviews.isEmpty {
            shownFiles = files
            showFiles(files)
        }
    }

    private func show(_ state: State, before: State?) {
        let details = state.details
        showState(state)
        if before == nil || titleField.stringValue != tabTitle {
            titleField.attributedStringValue = PullRequestLook.text(tabTitle, size: 20, weight: .semibold)
        }
        composer.show(details)
        messageLabel.isHidden = details != nil
        messageLabel.stringValue = state.problem ?? "Loading\u{2026}"
        newCommits.superview?.isHidden = !state.isNew
        if state.isNew, before?.isNew != true { showNewCommits() }
        guard let details else { return }
        let old = before?.details
        if old == nil || old?.summary != details.summary || old?.checks != details.checks || old?.reviewers != details.reviewers || old?.additions != details.additions
            || old?.deletions != details.deletions || old?.fileCount != details.fileCount { showFacts(details) }
        if old?.body != details.body { showBody(details.body) }
        if old?.events != details.events { showEvents(details.events) }
    }

    // MARK: Parts

    private func showState(_ state: State) {
        stateBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let shown else { return }
        let image = NSImageView(image: ReviewLook.icon(shown.state, size: 15))
        let name = NSTextField(labelWithAttributedString: PullRequestLook.text(shown.stateName, weight: .medium, color: ReviewLook.color(shown.state)))
        let branches = state.details.map { "\($0.headBranch) \u{2192} \($0.baseBranch)" } ?? ""
        let place = NSTextField(labelWithAttributedString: PullRequestLook.text(["\(id.repository) \(id.label)", branches].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  "), color: .secondaryLabelColor))
        place.lineBreakMode = .byTruncatingMiddle
        place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        place.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let open = NSButton(title: "Open on \(id.service.name)", target: self, action: #selector(openPage(_:)))
        open.controlSize = .small
        open.isEnabled = state.details != nil
        var views: [NSView] = [image, name, place]
        if state.details != nil, let problem = state.problem {
            let warning = NSTextField(labelWithAttributedString: PullRequestLook.text("Not up to date", color: ReviewLook.running))
            warning.toolTip = problem
            views.append(warning)
        }
        for view in views + [open] { stateBar.addArrangedSubview(view) }
    }

    @objc private func openPage(_ sender: Any?) { if let details { Self.open(details.url) } }

    /// Addresses come from the service, where anyone can have written them.
    private static func open(_ url: URL) { if ["https", "http"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) } }

    private func showNewCommits() {
        newCommits.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let image = NSImageView(image: ReviewLook.symbol("arrow.triangle.2.circlepath", ReviewLook.running, size: 12) ?? NSImage())
        let text = NSTextField(labelWithAttributedString: PullRequestLook.text("New commits were pushed since you opened this."))
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let seen = NSButton(title: "OK", target: self, action: #selector(sawNewCommits(_:)))
        seen.controlSize = .small
        for view in [image, text, seen] as [NSView] { newCommits.addArrangedSubview(view) }
    }

    @objc func sawNewCommits(_ sender: Any?) {
        seenCommit = details?.headCommit
        update()
    }

    private func fact(_ title: String, _ pills: [NSView]) -> NSView {
        let caption = NSTextField(labelWithAttributedString: PullRequestLook.text(title, size: 11, color: .secondaryLabelColor))
        let row = NSStackView(views: pills)
        row.spacing = 6
        let stack = NSStackView(views: [caption, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    private func showFacts(_ details: PullRequestDetails) {
        let changes = NSMutableAttributedString(attributedString: PullRequestLook.text("\(details.fileCount) \(details.fileCount == 1 ? "file" : "files")  "))
        changes.append(PullRequestLook.counts(details.additions, details.deletions))
        var shown = [
            fact("Author", [PillView(image: Avatar.image(details.summary.author, size: 16), text: PullRequestLook.text(details.summary.author))]),
        ]
        if details.fileCount > 0 { shown.append(fact("Changes", [PillView(image: nil, text: changes)])) }
        if !details.checks.isEmpty {
            let checks = PullRequestLook.checks(details.checks)
            var pill: PillView?
            pill = PillView(image: ReviewLook.symbol(checks.symbol, checks.color, size: 12), text: PullRequestLook.text(checks.text), toolTip: "Show the checks") { [weak self, weak pill] in
                if let pill { self?.checkMenu(details.checks).popUp(positioning: nil, at: NSPoint(x: 0, y: pill.isFlipped ? pill.bounds.maxY + 4 : -4), in: pill) }
            }
            shown.append(fact("Checks", [pill!]))
        }
        // Others ask whom they want for their own.
        let canAsk = details.isOwn && [.open, .draft].contains(details.summary.state)
        if !details.reviewers.isEmpty || canAsk {
            let limit = 4
            var pills: [NSView] = details.reviewers.prefix(limit).map { reviewer in
                let meaning = switch reviewer.state {
                case .approved: "approved"
                case .changesRequested: "requested changes"
                case .commented: "commented"
                case nil: "was asked"
                default: "reviewed"
                }
                let image = reviewer.isTeam ? ReviewLook.symbol("person.2.fill", .secondaryLabelColor, size: 10) : Avatar.image(reviewer.name, size: 16)
                return PillView(image: image, text: PullRequestLook.text(reviewer.name), trailing: PullRequestLook.symbol(reviewer.state), toolTip: meaning)
            }
            let hidden = details.reviewers.dropFirst(limit)
            if !hidden.isEmpty { pills.append(PillView(image: nil, text: PullRequestLook.text("+\(hidden.count)"), toolTip: hidden.map(\.name).joined(separator: ", "))) }
            if canAsk {
                pills.append(PillView(image: ReviewLook.symbol("plus", .secondaryLabelColor, size: 10), text: PullRequestLook.text("Add"), toolTip: "Ask more people for a review") { [weak self] in self?.pickReviewers() })
            }
            shown.append(fact("Reviewers", pills))
        }
        facts.show(shown)
    }

    private(set) var picker: NSPopover?

    func pickReviewers() {
        guard picker?.isShown != true else { return }
        let content = ReviewerPicker(load: { [monitor, id] in try await monitor.candidates(for: id) }, send: { [monitor, id] in try await monitor.request($0, for: id) })
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = false
        popover.contentViewController = content
        content.onDone = { [weak popover] in popover?.close() }
        picker = popover
        // Not at the button, which is made anew with every change.
        popover.show(relativeTo: facts.items.last?.frame ?? facts.bounds, of: facts, preferredEdge: .maxY)
    }

    func checkMenu(_ checks: [PullRequestCheck]) -> NSMenu {
        let order: [CheckState] = [.failed, .running, .passed, .skipped]
        let menu = MenuAction.menu(order.flatMap { state in checks.filter { $0.state == state } }.map { check in
            MenuAction(check.name, isEnabled: check.url != nil) { if let url = check.url { Self.open(url) } }
        })
        for item in menu.items {
            guard let check = checks.first(where: { $0.name == item.title }) else { continue }
            let (name, color) = PullRequestLook.symbol(check.state)
            item.image = ReviewLook.symbol(name, color, size: 12)
        }
        return menu
    }

    private func replace(_ stack: NSStackView, with views: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for view in views {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func showBody(_ text: String) {
        let isEmpty = ReviewText.clean(text).isEmpty
        replace(body, with: [TextBlock(isEmpty ? PullRequestLook.text("No description.", size: 13, color: .secondaryLabelColor) : ReviewText.render(text))])
    }

    private func heading(_ text: String) -> NSView {
        let label = NSTextField(labelWithAttributedString: PullRequestLook.text(text, weight: .medium, color: .secondaryLabelColor))
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return label
    }

    private func showFiles(_ files: ReviewMonitor.Files?) {
        guard let files else { return replace(fileList, with: details == nil ? [] : [heading("Files")]) }
        let title = heading("Files  \(files.files.count)")
        var views = [title]
        views += files.files.prefix(Self.shownFiles).map { file in PullFileRow(file) { [weak self] in self?.onOpenFile(file.file, nil) } }
        if files.files.count > Self.shownFiles { views.append(heading("\(files.files.count - Self.shownFiles) more are on \(id.service.name)")) }
        replace(fileList, with: views)
        fileList.setCustomSpacing(8, after: title)
    }

    // MARK: What was said

    private func showEvents(_ events: [PullRequestEvent]) {
        replace(activity, with: events.isEmpty ? [] : [heading("Activity")] + events.map(view))
    }

    private func view(for event: PullRequestEvent) -> NSView {
        let (verb, color): (String, NSColor) = switch event.review {
        case .approved: ("approved", ReviewLook.open)
        case .changesRequested: ("requested changes", ReviewLook.closed)
        case .dismissed: ("had a review that was dismissed", .secondaryLabelColor)
        case nil: ("commented", .secondaryLabelColor)
        default: ("reviewed", .secondaryLabelColor)
        }
        let line = NSMutableAttributedString(attributedString: PullRequestLook.text(event.author, weight: .semibold))
        line.append(PullRequestLook.text(" \(verb)", color: color))
        line.append(PullRequestLook.text("  \u{00B7}  \(ReviewLook.age(event.date))", color: .tertiaryLabelColor))
        let label = NSTextField(labelWithAttributedString: line)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = event.date.formatted(date: .abbreviated, time: .shortened)
        var parts: [NSView] = [label]
        if !ReviewText.clean(event.body).isEmpty { parts.append(TextBlock(ReviewText.render(event.body))) }
        for comment in event.comments {
            let place = comment.path + (comment.line.map { ":\($0)" } ?? "")
            let button = NSButton(title: place, target: self, action: #selector(openComment(_:)))
            button.isBordered = false
            button.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            button.contentTintColor = ChatTheme.link
            button.lineBreakMode = .byTruncatingHead
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.identifier = NSUserInterfaceItemIdentifier(comment.path)
            button.tag = comment.line ?? 0
            parts.append(CardView(NSStackView(views: [button, TextBlock(ReviewText.render(comment.body))]), isVertical: true))
        }
        let text = NSStackView(views: parts)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 6
        let avatar = NSImageView(image: Avatar.image(event.author, size: 20))
        let row = NSView()
        for view in [avatar, text] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            avatar.topAnchor.constraint(equalTo: row.topAnchor, constant: -2),
            avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            text.topAnchor.constraint(equalTo: row.topAnchor),
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 30),
            text.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            text.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ] + parts.map { $0.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor) } + parts.dropFirst().map { $0.widthAnchor.constraint(equalTo: text.widthAnchor) })
        return row
    }

    @objc private func openComment(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue, let file = shownFiles?.files.first(where: { $0.file.path == path }) else { return NSSound.beep() }
        onOpenFile(file.file, sender.tag > 0 ? sender.tag : nil)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class SeparatorLine: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.separator.cgColor }
}

private final class ReviewBackground: NSView {
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.background.cgColor }
}

/// A rounded fill behind a stack.
private final class CardView: NSView {
    init(_ stack: NSStackView, isVertical: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        if isVertical {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 4
            stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 10, right: 12)
            for view in stack.arrangedSubviews { view.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -24).isActive = true }
            stack.arrangedSubviews.last?.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.backgroundColor = ChatTheme.cardBackground.cgColor
    }
}
