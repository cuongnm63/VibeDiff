import AppKit
import VibeDiffCore

// MARK: Pull requests

extension ProjectWindowController {
    func setUpReviews() {
        let list = sidebar.reviews
        list.onOpen = { [weak self] in self?.showReview($0.id, $0) }
        list.onLogIn = { [weak self] in self?.logInForReviews() }
        strip.showService(project.reviewService)
        fileTabs.onReview = { [weak self] in self?.reviewChanged() }
        findReviewSource()
    }

    @objc func showReviews(_ sender: Any?) { showSidebar(.reviews) }

    /// The remotes can change while the window is open; they are read again whenever the list is opened.
    func findReviewSource(again: Bool = false) {
        guard model.root != nil else {
            // A folder without a repository.
            if model.errorMessage != nil { use(.gitHub) }
            return
        }
        guard again ? !isFindingSource : repositoryTask == nil else { return }
        isFindingSource = true
        repositoryTask = Task { [weak self, model, reviewMonitors] in
            let found = try? await reviewMonitors.source(of: model)
            guard let self, !Task.isCancelled else { return }
            isFindingSource = false
            // Without remotes the user's pull requests on GitHub are still of use.
            use(found?.source ?? .gitHub)
            sidebar.reviews.ownRepositories = found?.repositories ?? []
        }
    }

    private func use(_ source: ReviewSource) {
        let monitor = reviewMonitors.monitor(for: source)
        guard monitor !== reviews else { return }
        reviewObserver.map(NotificationCenter.default.removeObserver)
        reviews.forget(self)
        if fileTabs.review != nil { fileTabs.closeReview() }
        reviews = monitor
        project.reviewService = source.service
        strip.showService(source.service)
        sidebar.reviews.monitor = monitor
        sidebar.reviews.isReady = true
        reviewObserver = monitor.observe { [weak self] in self?.showReviewState() }
        watchReviews()
        showReviewState()
    }

    private func logInForReviews() {
        let command = switch reviews.service {
        case .gitHub: "gh auth login"
        case .gitLab: "glab auth login --hostname \(reviews.source.host)"
        case .bitbucket: ""
        }
        if command.isEmpty { return askForToken() }
        codeArea.showPanel(true)
        panel.openTerminal(command: command)
    }

    func showReview(_ id: PullRequestID, _ summary: PullRequest? = nil) {
        if fileTabs.review?.id != id {
            let review = PullRequestViewController(id: id, summary: summary, monitor: reviews)
            review.onOpenFile = { [weak self, weak review] file, line in if let review { self?.showFiles(of: review, file: file.path, line: line) } }
            review.onSend = { [weak self, weak review] answer, text, pull in
                if let review { self?.askAndSend(answer, text, pull, from: review) }
            }
            fileTabs.show(review)
        } else if let review = fileTabs.review {
            fileTabs.show(review)
        }
        reviewChanged()
    }

    private func reviewChanged() {
        showOpenFile()
        watchReviews()
    }

    /// The pull request on screen, also while only the window with its files is.
    var shownReview: PullRequestID? { fileTabs.isReviewShown ? fileTabs.review?.id : pullFile?.revision?.pullRequest }

    // MARK: Its files

    private var pullPopup: FilesPopup? { pullPanel?.contentViewController as? FilesPopup }
    private var pullFile: ChangedFile? { pullPopup?.preview.file }

    private func showFiles(of review: PullRequestViewController, file: String, line: Int?) {
        guard let window, let files = reviews.files[review.id] else { return NSSound.beep() }
        // After a push it is about another commit.
        let id = "\(review.id.repository)\(review.id.label) \(files.commit)"
        if let pullPopup, pullPopup.id == id {
            pullPopup.choose(file, line: line)
            pullPanel?.open(over: window)
            return
        }
        pullPanel?.close()
        let preview = DiffPreview(folder: folder, mode: store.diffMode) { [reviews] in try await reviews.load($0) }
        let popup = FilesPopup(id: id, heading: review.tabTitle, detail: "\(review.id.repository) \(review.id.label)  \u{00B7}  \(files.commit.prefix(7))", file: file, line: line, preview: preview) {
            (review.tabTitle, files.files.map(\.file))
        }
        let view = preview.code.codeView
        view.onComment = { [weak self] in self?.openThread(at: $0, area: $1) }
        view.onSendSelection = { [weak self, weak preview, weak view] in
            if let view, let file = preview?.file { self?.sendSelection(of: view, in: file) }
        }
        view.onMenu = { [weak self, weak view] in
            guard let view else { return nil }
            return MenuAction.menu([
                MenuAction("Copy", isEnabled: view.hasSelection) { view.copy(nil) },
                MenuAction("Send Selection to Claude", isEnabled: view.selectedCode != nil) { view.onSendSelection?() },
                MenuAction("Comment on Selection\u{2026}", isEnabled: view.selectionToComment != nil) {
                    if let spot = view.selectionToComment { self?.openThread(at: spot.key, area: spot.area) }
                },
            ])
        }
        preview.onLoad = { [weak self] in self?.showLineComments() }
        let panel = PopupPanel(title: "\(review.id.service.request.capitalized) \(review.id.label)", content: popup, size: NSSize(width: min(1200, window.frame.width - 80), height: min(760, window.frame.height - 80)))
        panel.onClose = { [weak self, weak panel] in
            popup.stop()
            guard let self, pullPanel === panel else { return }
            threadPopover?.close()
            pullPanel = nil
            watchReviews()
        }
        pullPanel = panel
        panel.open(over: window)
        popup.list.focus()
        watchReviews()
    }

    /// Only what can be seen is asked for often.
    func watchReviews() {
        let isListShown = sidebar.isOpen && sidebar.shown == .reviews
        if sidebar.isOpen { split.showsReviews = isListShown }
        sidebar.reviews.shown = shownReview
        if isListShown, !wasListShown { findReviewSource(again: true) }
        wasListShown = isListShown
        if sidebar.reviews.isReady { reviews.watch(self, list: isListShown, pull: shownReview) }
    }

    private func showReviewState() {
        strip.showWaiting(reviews.inbox?[.waiting].count ?? 0)
        sidebar.reviews.update()
        showLineComments()
        guard let review = fileTabs.review else { return }
        let title = review.tabTitle
        review.update()
        if review.tabTitle != title { fileTabs.reviewChanged() }
    }

    // MARK: Comments on lines

    /// The threads in the file on screen; those of a later commit are about other lines.
    private func threads(in file: ChangedFile) -> [PullRequestThread] {
        guard let revision = file.revision, let id = revision.pullRequest, let details = reviews.details[id], details.headCommit == revision.commit else { return [] }
        return details.threads.filter { $0.spot.path == file.path }
    }

    private func key(_ spot: CodeSpot) -> CodeView.LineKey { .init(side: spot.isOld ? .old : .new, line: spot.lines.upperBound - 1) }

    func showLineComments() {
        guard let file = pullFile, let view = pullPopup?.preview.code.codeView else { return }
        let threads = threads(in: file)
        view.comments = LineComments(lines: Dictionary(threads.map { (key($0.spot), $0.isResolved) }) { $0 && $1 })
        if let openSpot, let shown = threadPopover?.contentViewController as? ThreadViewController, openSpot.spot.path == file.path {
            shown.show(threads.filter { key($0.spot) == key(openSpot.spot) }.flatMap(\.comments))
        }
    }

    func openThread(at key: CodeView.LineKey, area: NSRect) {
        guard let code = pullPopup?.preview.code, let file = pullFile, let revision = file.revision, let id = revision.pullRequest else { return }
        let reviews = reviews, view = code.codeView
        if let now = reviews.details[id]?.headCommit, now != revision.commit {
            return showHint("New commits were pushed since this file was opened. Open it again from the \(id.service.request) to comment on it.", area: area, of: view)
        }
        let known = threads(in: file), selected = view.commentedLines(at: key)
        // A selection that ends at somebody's comment would become an answer to it.
        let isTaken = known.contains { self.key($0.spot) == .init(side: key.side, line: selected.upperBound - 1) }
        let key = isTaken ? key : .init(side: key.side, line: selected.upperBound - 1), here = known.filter { self.key($0.spot) == key }
        let lines = here.first?.spot.lines ?? (isTaken ? (key.line + 1)...(key.line + 1) : selected)
        // The services know a renamed file by its new name, also for the lines of before.
        let spot = CodeSpot(path: file.path, lines: lines, isOld: key.side == .old), draft = ReviewMonitor.LineDraft(id: id, spot: spot)
        let place = lines.count == 1 ? "line \(lines.lowerBound)" : "lines \(lines.lowerBound)\u{2013}\(lines.upperBound)"
        let content = ThreadViewController(title: "\((file.path as NSString).lastPathComponent), \(spot.isOld ? "removed " : "")\(place)", draft: reviews.lineDrafts[draft] ?? "")
        content.show(here.flatMap(\.comments))
        threadPopover?.close()
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = false
        popover.contentViewController = content
        content.onTextChange = { [reviews] in reviews.lineDrafts[draft] = $0.isEmpty ? nil : $0 }
        content.onCancel = { [weak code, weak popover] in
            popover?.close()
            code?.focus()
        }
        content.onSend = { [weak self, weak content, weak popover, reviews] text in
            guard let self, let content, !content.isSending else { return }
            guard let place = view.place(of: spot, oldPath: file.oldPath ?? file.path) else { return }
            let thread = threads(in: file).filter { self.key($0.spot) == key }
            content.isSending = true
            Task {
                do {
                    try await reviews.send(text, on: place, answering: thread.last { !$0.isResolved } ?? thread.last, of: id, commit: revision.commit)
                    content.isSending = false
                    popover?.close()
                    code.focus()
                } catch {
                    content.isSending = false
                    content.fail((error as? ReviewProblem)?.text ?? error.localizedDescription)
                }
            }
        }
        (threadPopover, openSpot) = (popover, draft)
        popover.show(relativeTo: area, of: view, preferredEdge: .maxY)
    }

    // MARK: Answering

    private func askAndSend(_ answer: ReviewAnswer, _ text: String, _ pull: PullRequestDetails, from review: PullRequestViewController) {
        // Written and sent with its own button; a review counts for more.
        if answer == .comment { return send(answer, text, pull, from: review) }
        let number = pull.id.label, isNew = pull.headCommit != review.seenCommit
        var detail = "\u{201C}\(pull.summary.title)\u{201D}\nin \(pull.id.repository), at commit \(pull.headCommit.prefix(7))."
        if isNew { detail += "\n\nNew commits were pushed since you opened it." }
        detail += "\n\n\(pull.id.service.name) shows this as your review, and tells the author." + (text.isEmpty ? "" : "\n\n\(text.prefix(400))")
        ask(answer == .approve ? "Approve \(number)?" : "Request changes to \(number)?", detail, button: answer == .approve ? "Approve" : "Request Changes") {
            $0.send(answer, text, pull, from: review)
        }
    }

    private func send(_ answer: ReviewAnswer, _ text: String, _ pull: PullRequestDetails, from review: PullRequestViewController) {
        review.composer.isSending = true
        let failure = switch answer {
        case .approve: "Could not approve \(pull.id.label)"
        case .requestChanges: "Could not request changes to \(pull.id.label)"
        case .comment: "Could not send the comment"
        }
        Task { [weak self, reviews] in
            defer { review.composer.isSending = false }
            do {
                try await reviews.send(answer, text, to: pull.id, commit: pull.headCommit)
                review.composer.clear(text)
            } catch {
                self?.report(failure, (error as? ReviewProblem)?.text ?? error.localizedDescription)
            }
        }
    }
}
