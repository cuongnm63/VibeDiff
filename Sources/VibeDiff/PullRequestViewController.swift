import AppKit
import VibeDiffCore

/// One pull request, laid out as reviews are in Linear: its name at the top, and two pages. Overview has what it is about, who reviews it,
/// its files and what was said, with the answer below; Diff has the files beside the code.
/// It is drawn again part by part, so that a new comment moves nothing above it.
final class PullRequestViewController: NSViewController {
    enum Page { case overview, diff }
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

    private(set) var page = Page.overview
    let stateBar = NSStackView()
    let overviewButton = PillButton("Overview")
    let diffButton = PillButton("Diff")
    let reviewButton = PillButton("Review"), claudeButton = PillButton("Send to Claude")
    /// What the repository does usually, with what else it allows behind the arrow.
    let mergeButton = PillButton("Merge")
    private let modeSlot = NSStackView()
    let titleField = TextBlock(NSAttributedString())
    private let author = NSStackView()
    let facts = FlowView(gap: NSSize(width: 36, height: 22))
    let newCommits = NSStackView()
    let body = NSStackView()
    let fileList = NSStackView()
    let activity = NSStackView()
    let composer = ReviewComposer()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private let overview = NSView(), diffArea = NSView()
    private let diffMessage = NSTextField(labelWithString: "")

    /// The files beside the code, made when they are first looked at, and again for other commits.
    private(set) var diff: FilesPopup?
    /// What to show once the files are known: from 1, the line of a comment.
    private var wanted: (path: String?, line: Int?) = (nil, nil)
    var makeDiff: (_ files: ReviewMonitor.Files, _ id: String, _ path: String?, _ line: Int?) -> FilesPopup? = { _, _, _, _ in nil }
    /// Another page or another diff is on screen.
    var onPage: () -> Void = {}
    var onSend: (ReviewAnswer, _ text: String, PullRequestDetails) -> Void = { _, _, _ in }
    var onMerge: (MergeMethod, PullRequestDetails) -> Void = { _, _ in }
    var onSendToClaude: (PullRequestDetails) -> Void = { _ in }
    var onSendThread: (PullRequestThread, PullRequestDetails) -> Void = { _, _ in }

    init(id: PullRequestID, summary: PullRequest?, monitor: ReviewMonitor) {
        self.id = id
        self.summary = summary
        self.monitor = monitor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var shown: PullRequest? { details?.summary ?? summary }
    var pullTitle: String { shown?.title ?? id.label }

    override func loadView() {
        let root = ReviewBackground()
        for stack in [body, fileList, activity] {
            stack.orientation = .vertical
            stack.alignment = .leading
        }
        body.spacing = 8
        fileList.spacing = 0
        activity.spacing = 12
        stateBar.spacing = 8
        stateBar.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 10)
        newCommits.spacing = 10
        newCommits.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8)
        author.spacing = 6
        messageLabel.textColor = .secondaryLabelColor
        for button in [overviewButton, diffButton, claudeButton, reviewButton, mergeButton] { button.target = self }
        claudeButton.action = #selector(sendToClaude(_:))
        claudeButton.fill = Theme.claudeButton
        claudeButton.toolTip = "Put this \(id.service.request) in the input of a chat beside it"
        overviewButton.action = #selector(overviewClicked(_:))
        diffButton.action = #selector(diffClicked(_:))
        reviewButton.action = #selector(reviewClicked(_:))
        mergeButton.action = #selector(mergeClicked(_:))
        mergeButton.fill = NSColor(srgbRed: 0.45, green: 0.31, blue: 0.82, alpha: 1)
        mergeButton.isHidden = true
        reviewButton.toolTip = "Write a comment, approve or request changes"

        let space = NSView()
        space.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let pages = NSStackView(views: [overviewButton, diffButton, space, modeSlot, reviewButton, mergeButton])
        pages.spacing = 6
        pages.setCustomSpacing(12, after: modeSlot)
        pages.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        pages.detachesHiddenViews = true
        let newCard = CardView(newCommits), content = NSStackView(views: [newCard, overview, diffArea])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 8
        content.detachesHiddenViews = true

        let top = NSStackView(views: [titleField, author, messageLabel]), bottom = NSStackView(views: [body, activity]), side = NSStackView(views: [facts, fileList])
        for stack in [top, bottom, side] {
            stack.orientation = .vertical
            stack.alignment = .leading
            for view in stack.arrangedSubviews { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        }
        top.spacing = 10
        bottom.spacing = 30
        side.spacing = 26
        let layout = OverviewLayout(top: top, side: side, bottom: bottom)
        facts.isColumn = layout.isWide == true
        layout.onChange = { [facts] in facts.isColumn = $0 }
        scroll.documentView = layout
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        composer.onSend = { [weak self] answer in
            guard let self, let details, !composer.isSending else { return }
            onSend(answer, composer.text, details)
        }
        composer.onTextChange = { [weak self] in if let self { monitor.drafts[id] = $0.isEmpty ? nil : $0 } }
        diffMessage.textColor = .secondaryLabelColor
        let line = SeparatorLine()
        func add(_ views: [NSView], to outer: NSView) {
            for view in views {
                view.translatesAutoresizingMaskIntoConstraints = false
                outer.addSubview(view)
            }
        }
        add([stateBar, line, pages, content], to: root)
        add([scroll, composer], to: overview)
        add([diffMessage], to: diffArea)
        layout.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stateBar.topAnchor.constraint(equalTo: root.topAnchor),
            stateBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stateBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stateBar.heightAnchor.constraint(equalToConstant: 42),
            line.topAnchor.constraint(equalTo: stateBar.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            pages.topAnchor.constraint(equalTo: line.bottomAnchor),
            pages.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pages.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pages.heightAnchor.constraint(equalToConstant: 44),
            content.topAnchor.constraint(equalTo: pages.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            newCard.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -24),
            overview.widthAnchor.constraint(equalTo: content.widthAnchor),
            diffArea.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.topAnchor.constraint(equalTo: overview.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: overview.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: overview.trailingAnchor),
            composer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            composer.bottomAnchor.constraint(equalTo: overview.bottomAnchor, constant: -16),
            composer.leadingAnchor.constraint(equalTo: layout.main.leadingAnchor, constant: -12),
            composer.trailingAnchor.constraint(equalTo: layout.main.trailingAnchor, constant: 12),
            layout.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            layout.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            layout.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            diffMessage.centerXAnchor.constraint(equalTo: diffArea.centerXAnchor),
            diffMessage.centerYAnchor.constraint(equalTo: diffArea.centerYAnchor),
        ])
        for view in [overview, diffArea] { view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical) }
        view = root
        if let draft = monitor.drafts[id] { composer.textView.string = draft }
        showPage()
        update()
    }

    func focus() {
        if page == .diff, let diff { return diff.focus() }
        view.window?.makeFirstResponder(composer.textView.isEditable ? composer.textView : view)
    }

    // MARK: Pages

    @objc private func overviewClicked(_ sender: Any?) { show(.overview) }
    @objc private func diffClicked(_ sender: Any?) { show(.diff) }
    @objc private func reviewClicked(_ sender: Any?) {
        show(.overview)
        view.window?.makeFirstResponder(composer.textView)
    }

    func show(_ new: Page) {
        loadViewIfNeeded()
        page = new
        if new == .diff { showDiff() }
        showPage()
        onPage()
    }

    /// `line`: from 1.
    func openFile(_ path: String, line: Int? = nil) {
        wanted = (path, line)
        show(.diff)
        diff?.focus()
    }

    private func showPage() {
        overviewButton.isSelected = page == .overview
        diffButton.isSelected = page == .diff
        overview.isHidden = page != .overview
        diffArea.isHidden = page != .diff
        reviewButton.isHidden = page != .diff
        modeSlot.isHidden = page != .diff || diff == nil
    }

    /// Those files that belong to the latest commit; others would be opened as if they were.
    private var currentFiles: ReviewMonitor.Files? { monitor.files[id].flatMap { $0.commit == details?.headCommit ? $0 : nil } }

    private func showDiff() {
        guard let files = currentFiles else {
            diffMessage.stringValue = diff == nil ? monitor.failures[id]?.text ?? "Loading\u{2026}" : ""
            return
        }
        // After a push it is about another commit.
        let name = "\(id.repository)\(id.label) \(files.commit)"
        if let diff, diff.id == name {
            if let path = wanted.path { diff.choose(path, line: wanted.line) }
        } else if let new = makeDiff(files, name, wanted.path ?? diff?.preview.file?.path, wanted.line) {
            closeDiff()
            diff = new
            diffMessage.stringValue = ""
            addChild(new)
            new.view.translatesAutoresizingMaskIntoConstraints = false
            diffArea.addSubview(new.view)
            NSLayoutConstraint.activate([
                new.view.topAnchor.constraint(equalTo: diffArea.topAnchor), new.view.bottomAnchor.constraint(equalTo: diffArea.bottomAnchor),
                new.view.leadingAnchor.constraint(equalTo: diffArea.leadingAnchor), new.view.trailingAnchor.constraint(equalTo: diffArea.trailingAnchor),
            ])
            modeSlot.addArrangedSubview(new.modes)
        }
        wanted = (nil, nil)
    }

    func closeDiff() {
        diff?.stop()
        diff?.modes.removeFromSuperview()
        diff?.view.removeFromSuperview()
        diff?.removeFromParent()
        diff = nil
    }

    /// The code on screen, while the page with the files is.
    var shownDiff: FilesPopup? { page == .diff ? diff : nil }

    /// Takes what the monitor knows now.
    func update() {
        guard isViewLoaded else { return }
        details = monitor.details[id]
        if seenCommit == nil { seenCommit = details?.headCommit }
        composer.viewer = monitor.inbox?.viewer ?? ""
        let state = State(details: details, problem: monitor.failures[id]?.text, isNew: details.map { $0.headCommit != seenCommit } ?? false)
        if state != shownState {
            let before = shownState
            shownState = state
            show(state, before: before)
        }
        let files = currentFiles
        if files != shownFiles || fileList.arrangedSubviews.isEmpty {
            shownFiles = files
            showFiles(files)
        }
        // It was asked for before the files were known. One that is read already stays until the user has seen that there is a newer one.
        if page == .diff, diff == nil {
            showDiff()
            showPage()
            if diff != nil { onPage() }
        }
    }

    private func show(_ state: State, before: State?) {
        let details = state.details
        showState(state)
        if before == nil || titleField.stringValue != pullTitle {
            titleField.attributedStringValue = PullRequestLook.text(pullTitle, size: 24, weight: .semibold)
        }
        composer.show(details)
        showMerge()
        messageLabel.isHidden = details != nil
        messageLabel.stringValue = state.problem ?? "Loading\u{2026}"
        newCommits.superview?.isHidden = !state.isNew
        if state.isNew, before?.isNew != true { showNewCommits() }
        let old = before?.details
        if before == nil || old?.summary.author != details?.summary.author || old?.headBranch != details?.headBranch || old?.baseBranch != details?.baseBranch { showAuthor(details) }
        guard let details else { return }
        diffButton.detail = details.fileCount > 0 ? String(details.fileCount) : ""
        if old == nil || old?.summary != details.summary || old?.checks != details.checks || old?.reviewers != details.reviewers || old?.merging != details.merging { showFacts(details) }
        if old?.body != details.body { showBody(details.body) }
        if old?.events != details.events || old?.threads != details.threads || old?.outdatedThreads != details.outdatedThreads { showActivity(details) }
    }

    // MARK: Merging

    var isMerging = false { didSet { showMerge() } }

    private func showMerge() {
        let options = details?.merging
        mergeButton.isHidden = options == nil
        guard let options else { return }
        mergeButton.title = isMerging ? "Merging\u{2026}" : options.methods[0].title
        mergeButton.isEnabled = !isMerging && options.blocker == nil
        mergeButton.toolTip = options.blocker.map { "Cannot be merged: \($0)" } ?? details.map { options.methods[0].meaning(into: $0.baseBranch) }
        if options.methods.count == 1 || isMerging { mergeButton.arrowMenu = nil } else { mergeButton.arrowMenu = { [weak self] in MenuAction.menu(self?.mergeActions ?? []) } }
    }

    private var mergeActions: [MenuAction] {
        let options = details?.merging
        return (options?.methods ?? []).map { method in MenuAction(method.title, isEnabled: options?.blocker == nil && !isMerging) { [weak self] in self?.merge(by: method) } }
    }

    private func merge(by method: MergeMethod) { if let details, !isMerging { onMerge(method, details) } }

    @objc private func mergeClicked(_ sender: Any?) { if let method = details?.merging?.methods.first { merge(by: method) } }

    // MARK: Parts

    private func showState(_ state: State) {
        stateBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let shown else { return }
        let image = NSImageView(image: ReviewLook.icon(shown.state, size: 15))
        image.toolTip = shown.stateName
        let name = NSTextField(labelWithAttributedString: PullRequestLook.text(shown.title, weight: .medium))
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [image, name]
        if let details = state.details, details.fileCount > 0 { views.append(PullRequestLook.line(PullRequestLook.counts(details.additions, details.deletions))) }
        let more = IconButton("ellipsis", "More", size: 24)
        more.target = self
        more.action = #selector(showMore(_:))
        let space = NSView()
        space.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        views += [more, space]
        if state.details != nil, let problem = state.problem {
            let warning = PullRequestLook.line(PullRequestLook.text("Not up to date", size: 13, color: ReviewLook.running))
            warning.toolTip = problem
            views.append(warning)
        }
        let number = NSMutableAttributedString(attributedString: PullRequestLook.code((id.repository as NSString).lastPathComponent + id.label)), style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        number.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: number.length))
        let place = NSTextField(labelWithAttributedString: number)
        place.toolTip = "\(id.repository) \(id.label)"
        place.usesSingleLineMode = true
        place.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(200), for: .horizontal)
        let link = IconButton("link", "Copy Link", size: 24), open = IconButton("arrow.up.right.square", "Open on \(id.service.name)", size: 24)
        for (button, action) in [(link, #selector(copyLink(_:))), (open, #selector(openPage(_:)))] {
            button.target = self
            button.action = action
            button.isEnabled = state.details != nil
        }
        claudeButton.isEnabled = state.details != nil
        for view in views + [place, link, open, claudeButton] { stateBar.addArrangedSubview(view) }
        stateBar.setCustomSpacing(10, after: open)
        stateBar.setCustomSpacing(14, after: place)
        stateBar.setCustomSpacing(4, after: link)
    }

    /// Who wants which branch where.
    private func showAuthor(_ details: PullRequestDetails?) {
        author.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let shown else { return }
        let name = PullRequestLook.line(PullRequestLook.text(shown.author, weight: .medium))
        // Before the window would have to grow for it.
        name.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(490), for: .horizontal)
        var views: [NSView] = [NSImageView(image: Avatar.image(shown.author, size: 18)), name]
        if let details {
            let branches = PullRequestLook.line(PullRequestLook.code("\(details.baseBranch) \u{2190} \(details.headBranch)"))
            branches.toolTip = "Into \(details.baseBranch), from \(details.headBranch)"
            branches.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views += [PullRequestLook.line(PullRequestLook.text("\u{00B7}", color: .tertiaryLabelColor)), branches]
        }
        let space = NSView()
        space.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        for view in views + [space] { author.addArrangedSubview(view) }
    }

    @objc private func sendToClaude(_ sender: Any?) { if let details { onSendToClaude(details) } }

    func moreMenu() -> NSMenu {
        let canAsk = details.map(Self.canAsk) ?? false, branch = details?.headBranch
        return MenuAction.menu([
            MenuAction("Open on \(id.service.name)", isEnabled: details != nil) { [weak self] in self?.openPage(nil) },
            MenuAction("Copy Link", isEnabled: details != nil) { [weak self] in self?.copyLink(nil) },
            MenuAction("Copy Branch Name", isEnabled: branch != nil) { if let branch { Self.copy(branch) } },
            MenuAction("Ask for a Review\u{2026}", isEnabled: canAsk) { [weak self] in
                self?.show(.overview)
                self?.pickReviewers()
            },
        ] + mergeActions)
    }

    @objc private func showMore(_ sender: NSButton) { moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 4 : -4), in: sender) }
    @objc private func copyLink(_ sender: Any?) { if let details { Self.copy(details.url.absoluteString) } }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Others ask whom they want for their own.
    private static func canAsk(_ details: PullRequestDetails) -> Bool { details.isOwn && [.open, .draft].contains(details.summary.state) }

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
        for view in [image, text, seen] as [NSView] { newCommits.addArrangedSubview(view) }
    }

    @objc func sawNewCommits(_ sender: Any?) {
        seenCommit = details?.headCommit
        update()
        if page == .diff { show(.diff) }
    }

    private func fact(_ title: String, _ rows: [NSView]) -> NSView {
        let caption = heading(title, inset: OverviewLayout.rowInset)
        let stack = NSStackView(views: [caption] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.setCustomSpacing(6, after: caption)
        for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private func showFacts(_ details: PullRequestDetails) {
        let status = details.summary.state == .merged ? details.summary.mergedBy.map { "Merged by \($0)" } ?? "Merged" : details.summary.stateName
        var state = [SideRow(image: ReviewLook.icon(details.summary.state, size: 15), text: PullRequestLook.text(status))]
        // A draft says so already.
        if let blocker = details.merging?.blocker, details.summary.state != .draft {
            state.append(SideRow(image: ReviewLook.symbol("exclamationmark.circle", ReviewLook.running, size: 13), text: PullRequestLook.text(blocker, color: .secondaryLabelColor), toolTip: "Cannot be merged: \(blocker)"))
        }
        var shown = [fact("Status", state)]
        let canAsk = Self.canAsk(details)
        if !details.reviewers.isEmpty || canAsk {
            let limit = 6
            var rows: [NSView] = details.reviewers.prefix(limit).map { reviewer in
                let meaning = switch reviewer.state {
                case .approved: "approved"
                case .changesRequested: "requested changes"
                case .commented: "commented"
                case nil: "was asked"
                default: "reviewed"
                }
                let image = reviewer.isTeam ? ReviewLook.symbol("person.2.fill", .secondaryLabelColor, size: 11) : Avatar.image(reviewer.name, size: 18)
                return SideRow(image: image, text: PullRequestLook.text(reviewer.name), trailing: PullRequestLook.symbol(reviewer.state), toolTip: meaning)
            }
            let hidden = details.reviewers.dropFirst(limit)
            if !hidden.isEmpty { rows.append(SideRow(image: nil, text: PullRequestLook.text("\(hidden.count) more", color: .secondaryLabelColor), toolTip: hidden.map(\.name).joined(separator: ", "))) }
            if canAsk {
                let add = SideRow(image: ReviewLook.symbol("plus", .secondaryLabelColor, size: 11), text: PullRequestLook.text("Add", color: .secondaryLabelColor), toolTip: "Ask more people") { [weak self] in self?.pickReviewers() }
                rows.append(add)
                addRow = add
            }
            shown.append(fact("Reviewers", rows))
        }
        if !details.checks.isEmpty { shown.append(fact("Changes", checkRows(details.checks))) }
        facts.show(shown)
    }

    /// How they are together, and by name those that did not pass.
    private func checkRows(_ checks: [PullRequestCheck]) -> [NSView] {
        let all = PullRequestLook.checks(checks), limit = 5
        var row: SideRow?
        row = SideRow(image: ReviewLook.symbol(all.symbol, all.color, size: 13), text: PullRequestLook.text(all.text), trailing: PullRequestLook.bar(checks), toolTip: "Show the checks") { [weak self, weak row] in
            if let row { self?.checkMenu(checks).popUp(positioning: nil, at: NSPoint(x: 0, y: row.isFlipped ? row.bounds.maxY + 4 : -4), in: row) }
        }
        let open = [CheckState.failed, .running].flatMap { state in checks.filter { $0.state == state } }
        return [row!] + open.prefix(limit).map { check in
            let (symbol, color) = PullRequestLook.symbol(check.state), url = check.url
            return SideRow(image: ReviewLook.symbol(symbol, color, size: 13), text: PullRequestLook.text(check.name, color: .secondaryLabelColor), toolTip: url == nil ? "" : "Open it",
                           onClick: url.map { url in { Self.open(url) } })
        }
    }

    private(set) var picker: NSPopover?
    private weak var addRow: NSView?

    func pickReviewers() {
        guard picker?.isShown != true else { return }
        let content = ReviewerPicker(load: { [monitor, id] in try await monitor.candidates(for: id) }, send: { [monitor, id] in try await monitor.request($0, for: id) })
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = false
        popover.contentViewController = content
        content.onDone = { [weak popover] in popover?.close() }
        picker = popover
        facts.layoutSubtreeIfNeeded()
        // At the place of the row, not at the row itself, which is made anew with every change.
        popover.show(relativeTo: addRow.map { $0.convert($0.bounds, to: facts) } ?? facts.bounds, of: facts, preferredEdge: .maxY)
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
        replace(body, with: [TextBlock(isEmpty ? PullRequestLook.text("No description.", size: 14, color: .tertiaryLabelColor) : ReviewText.render(text))])
    }

    private func heading(_ text: String, inset: CGFloat = 0) -> NSView {
        let title = NSMutableAttributedString(attributedString: PullRequestLook.text(text, color: .secondaryLabelColor)), style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = inset
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))
        let label = NSTextField(labelWithAttributedString: title)
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return label
    }

    private func showFiles(_ files: ReviewMonitor.Files?) {
        guard let files else { return replace(fileList, with: details == nil ? [] : [heading("Files changed", inset: OverviewLayout.rowInset)]) }
        let title = heading("Files changed", inset: OverviewLayout.rowInset)
        var views = [title]
        views += files.files.prefix(Self.shownFiles).map { file in PullFileRow(file) { [weak self] in self?.openFile(file.file.path) } }
        if files.files.count > Self.shownFiles { views.append(heading("\(files.files.count - Self.shownFiles) more are on \(id.service.name)", inset: OverviewLayout.rowInset)) }
        replace(fileList, with: views)
        fileList.setCustomSpacing(6, after: title)
    }

    // MARK: What was said

    /// By their threads: what is typed in one stays while others change.
    private(set) var cards: [String: ThreadCard] = [:]

    private func showActivity(_ details: PullRequestDetails) {
        let threads = details.threads + details.outdatedThreads
        let first = Dictionary(threads.map { ($0.comments[0].id, $0) }) { first, _ in first }
        let answers = Set(threads.flatMap { $0.comments.dropFirst().map(\.id) })
        let focused = cards.values.first { ($0.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true }
        var shown: Set<String> = [], items: [(date: Date, view: NSView)] = []
        for event in details.events {
            let own = event.comments.compactMap { $0.id.flatMap { first[$0] } }, others = event.comments.filter { comment in comment.id.map { first[$0] == nil && !answers.contains($0) } ?? true }
            let hasText = !ReviewText.clean(event.body).isEmpty
            shown.formUnion(own.map(\.id))
            // An answer stands in its thread.
            if !hasText, own.isEmpty, others.isEmpty, !event.comments.isEmpty, event.review == nil || event.review == .commented { continue }
            if !hasText, event.review == nil, own.count == 1, others.isEmpty {
                items.append((event.date, card(own[0], author: nil)))
            } else {
                items.append((event.date, view(for: event, hasText: hasText, threads: own, others: others)))
            }
        }
        for thread in threads where !shown.contains(thread.id) { items.append((thread.comments[0].date, card(thread, author: nil))) }
        let known = Set(threads.map(\.id))
        cards = cards.filter { known.contains($0.key) }
        let title = NSTextField(labelWithAttributedString: PullRequestLook.text("Activity", size: 15, weight: .semibold))
        replace(activity, with: items.isEmpty ? [] : [title] + items.sorted { $0.date < $1.date }.map(\.view))
        if let focused, focused.window != nil { focused.window?.makeFirstResponder(focused.reply.textView) }
    }

    private func card(_ thread: PullRequestThread, author: String?) -> ThreadCard {
        if let known = cards[thread.id] {
            known.show(thread)
            return known
        }
        let card = ThreadCard(thread, author: author, viewer: monitor.inbox?.viewer ?? "", draft: monitor.threadDrafts[thread.id] ?? "")
        card.reply.onTextChange = { [monitor] in monitor.threadDrafts[thread.id] = $0.isEmpty ? nil : $0 }
        card.onOpen = { [weak self] thread in self?.openThread(thread) }
        card.onSendToClaude = { [weak self] thread in if let self, let details { onSendThread(thread, details) } }
        card.onSend = { [weak self, weak card] text, resolves, thread in if let card { self?.send(text, resolves, thread, from: card) } }
        cards[thread.id] = card
        return card
    }

    private func send(_ text: String, _ resolves: Bool?, _ thread: PullRequestThread, from card: ThreadCard) {
        guard !card.isSending, !text.isEmpty || resolves != nil else { return }
        card.isSending = true
        card.fail(nil)
        Task { [monitor, id, weak card] in
            do {
                if !text.isEmpty {
                    try await monitor.reply(text, to: thread, of: id)
                    card?.isSending = false
                    card?.reply.clear(text)
                    card?.isSending = resolves != nil
                }
                if let resolves { try await monitor.resolve(thread, resolves, of: id) }
                card?.isSending = false
            } catch {
                card?.isSending = false
                card?.fail((error as? ReviewProblem)?.text ?? error.localizedDescription)
            }
        }
    }

    private func openThread(_ thread: PullRequestThread) {
        guard let file = shownFiles?.files.first(where: { $0.file.path == thread.spot.path }) else { return NSSound.beep() }
        openFile(file.file.path, line: thread.spot.isOld ? nil : thread.spot.lines.upperBound)
    }

    /// One line, or a box with what was written and the threads that began with it.
    private func view(for event: PullRequestEvent, hasText: Bool, threads: [PullRequestThread], others: [PullRequestEvent.LineComment]) -> NSView {
        let (line, tag, symbol, color): (String, String?, String, NSColor) = switch event.review {
        case .approved: ("Approved by", "Approved", "checkmark", ReviewLook.open)
        case .changesRequested: ("Changes requested by", "Changes requested", "exclamationmark.circle", ReviewLook.closed)
        case .dismissed: ("Review dismissed of", "Dismissed", "minus.circle", .secondaryLabelColor)
        case nil: ("Commented by", nil, "bubble.left", .secondaryLabelColor)
        default: ("Reviewed by", "Reviewed", "bubble.left", .secondaryLabelColor)
        }
        guard hasText || !threads.isEmpty || !others.isEmpty else {
            let label = PullRequestLook.line(PullRequestLook.text("\(line) \(event.author) \u{00B7} \(ReviewLook.age(event.date))", color: .secondaryLabelColor))
            label.toolTip = event.date.formatted(date: .abbreviated, time: .shortened)
            let picture = NSImageView(image: ReviewLook.symbol(symbol, color, size: 12) ?? NSImage()), row = NSStackView(views: [picture, label])
            picture.widthAnchor.constraint(equalToConstant: 18).isActive = true
            row.spacing = 7
            row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
            return row
        }
        var parts: [NSView] = [ThreadCard.who(event.author, event.date, tag.map { TagView($0, color: color, symbol: symbol) })]
        if hasText { parts.append(TextBlock(ReviewText.render(event.body))) }
        parts += threads.map { card($0, author: event.author) }
        for comment in others {
            let button = NSButton(title: comment.path + (comment.line.map { ":\($0)" } ?? ""), target: self, action: #selector(openComment(_:)))
            button.isBordered = false
            button.font = ChatTheme.code(13)
            button.contentTintColor = ChatTheme.link
            button.lineBreakMode = .byTruncatingHead
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.identifier = NSUserInterfaceItemIdentifier(comment.path)
            button.tag = comment.line ?? 0
            parts += [SeparatorLine(height: 1), button, TextBlock(ReviewText.render(comment.body))]
        }
        return CardView(NSStackView(views: parts), isVertical: true)
    }

    @objc private func openComment(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue, let file = shownFiles?.files.first(where: { $0.file.path == path }) else { return NSSound.beep() }
        openFile(file.file.path, line: sender.tag > 0 ? sender.tag : nil)
    }
}

final class SeparatorLine: NSView {
    init(height: CGFloat? = nil) {
        super.init(frame: .zero)
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
            stack.spacing = 10
            stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)
            for view in stack.arrangedSubviews {
                let isWide = view is TextBlock || view is SeparatorLine || view is ThreadCard
                (isWide ? view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28) : view.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -28)).isActive = true
            }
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
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = ChatTheme.cardBorder.withAlphaComponent(0.6).cgColor
        layer?.backgroundColor = ChatTheme.cardBackground.cgColor
    }
}
