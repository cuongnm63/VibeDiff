import AppKit
import VibeDiffCore

// MARK: Pull requests

extension ProjectWindowController {
    func setUpReviews() {
        let list = sidebar.reviews
        list.onOpen = { [weak self] in self?.showReview($0.id, $0) }
        list.onLogIn = { [weak self] in self?.logInForReviews() }
        strip.showService(project.reviewService)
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
            use(found ?? .gitHub)
        }
    }

    private func use(_ source: ReviewSource) {
        let monitor = reviewMonitors.monitor(for: source)
        guard monitor !== reviews else { return }
        reviewObserver.map(NotificationCenter.default.removeObserver)
        reviews.forget(self)
        reviewScreen.close()
        reviews = monitor
        project.reviewService = source.service
        strip.showService(source.service)
        sidebar.reviews.monitor = monitor
        reviewScreen.describe()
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
        showProject()
        codeArea.showPanel(true)
        panel.openTerminal(command: command)
    }

    func showReview(_ id: PullRequestID, _ summary: PullRequest? = nil) {
        if !isReviewing { showSidebar(.reviews) }
        if reviewScreen.review?.id != id {
            let review = PullRequestViewController(id: id, summary: summary, monitor: reviews)
            review.makeDiff = { [weak self] in self?.makeDiff($0, id: $1, file: $2, line: $3) }
            review.onPage = { [weak self] in self?.showLineComments() }
            review.onSend = { [weak self, weak review] answer, text, pull in
                if let review { self?.askAndSend(answer, text, pull, from: review) }
            }
            review.onMerge = { [weak self, weak review] method, pull in
                if let review { self?.askAndMerge(pull, by: method, from: review) }
            }
            review.onSendToClaude = { [weak self] in self?.sendToClaude(ClaudeMention.pullRequest($0)) }
            review.onSendThread = { [weak self] in self?.sendToClaude(ClaudeMention.thread($0, of: $1)) }
            review.issue = { [weak self] in self?.linear.issue(of: $0) }
            review.onIssue = { [weak self] in self?.showIssue($0) }
            reviewScreen.show(review)
        }
        reviewScreen.review?.focus()
        watchReviews()
    }

    /// The pull request on screen.
    var shownReview: PullRequestID? { isReviewing ? reviewScreen.review?.id : nil }

    // MARK: Its files

    private var pullPreview: DiffPreview? { reviewScreen.review?.diff?.preview }
    private var pullFile: ChangedFile? { pullPreview?.file }

    private func makeDiff(_ files: ReviewMonitor.Files, id: String, file: String?, line: Int?) -> FilesPopup {
        threadPopover?.close()
        let preview = DiffPreview(folder: folder, mode: store.diffMode) { [reviews] in try await reviews.load($0) }
        let diff = FilesPopup(id: id, file: file, line: line, isFlat: true, preview: preview) { files.files.map(\.file) }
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
        return diff
    }

    /// Only what can be seen is asked for often.
    func watchReviews() {
        let isListShown = isReviewing
        sidebar.reviews.shown = shownReview
        if isListShown, !wasListShown { findReviewSource(again: true) }
        wasListShown = isListShown
        if sidebar.reviews.isReady { reviews.watch(self, list: isListShown, pull: shownReview) }
    }

    private func showReviewState() {
        strip.showWaiting(reviews.inbox?[.waiting].count ?? 0)
        sidebar.reviews.update()
        showLineComments()
        reviewScreen.review?.update()
        if let branch = reviewScreen.review?.details?.headBranch { linear.look(for: branch) }
    }

    // MARK: Comments on lines

    /// The threads in the file on screen; those of a later commit are about other lines.
    private func threads(in file: ChangedFile) -> [PullRequestThread] {
        guard let revision = file.revision, let id = revision.pullRequest, let details = reviews.details[id], details.headCommit == revision.commit else { return [] }
        return details.threads.filter { $0.spot.path == file.path }
    }

    private func key(_ spot: CodeSpot) -> CodeView.LineKey { .init(side: spot.isOld ? .old : .new, line: spot.lines.upperBound - 1) }

    func showLineComments() {
        guard let file = pullFile, let view = pullPreview?.code.codeView else { return }
        let threads = threads(in: file)
        view.comments = LineComments(lines: Dictionary(threads.map { (key($0.spot), $0.isResolved) }) { $0 && $1 })
        if let openSpot, let shown = threadPopover?.contentViewController as? ThreadViewController, openSpot.spot.path == file.path {
            let here = threads.filter { key($0.spot) == key(openSpot.spot) }
            shown.show(here.flatMap(\.comments))
            shown.isResolved = Self.answered(here).flatMap { $0.canResolve ? $0.isResolved : nil }
        }
    }

    /// The one that an answer goes to.
    private static func answered(_ threads: [PullRequestThread]) -> PullRequestThread? { threads.last { !$0.isResolved } ?? threads.last }

    func openThread(at key: CodeView.LineKey, area: NSRect) {
        guard let code = pullPreview?.code, let file = pullFile, let revision = file.revision, let id = revision.pullRequest else { return }
        let reviews = reviews, view = code.codeView
        if let now = reviews.details[id]?.headCommit, now != revision.commit {
            return showHint("New commits were pushed since this file was opened. Click OK above the files to see them, then comment.", area: area, of: view)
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
        content.isResolved = Self.answered(here).flatMap { $0.canResolve ? $0.isResolved : nil }
        content.onResolve = { [weak self, weak content, reviews] isResolved in
            guard let self, let content, let thread = Self.answered(threads(in: file).filter { self.key($0.spot) == key }) else { return }
            content.isSending = true
            Task {
                do { try await reviews.resolve(thread, isResolved, of: id) } catch { content.fail((error as? ReviewProblem)?.text ?? error.localizedDescription) }
                content.isSending = false
            }
        }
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
                    try await reviews.send(text, on: place, answering: Self.answered(thread), of: id, commit: revision.commit)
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

    private func askAndMerge(_ pull: PullRequestDetails, by method: MergeMethod, from review: PullRequestViewController) {
        var detail = "\u{201C}\(pull.summary.title)\u{201D}\nfrom \(pull.headBranch) into \(pull.baseBranch) of \(pull.id.repository), at commit \(pull.headCommit.prefix(7)).\n\n"
        detail += method.meaning(into: pull.baseBranch) + " VibeDiff cannot undo it."
        if pull.headCommit != review.seenCommit { detail += "\n\nNew commits were pushed since you opened it." }
        if pull.checks.contains(where: { $0.state == .failed }) { detail += "\n\nSome checks failed." } else if pull.checks.contains(where: { $0.state == .running }) { detail += "\n\nSome checks are still running." }
        ask("\(method.title) \(pull.id.label)?", detail, button: method.title) { window in
            review.isMerging = true
            Task { [weak window, reviews = window.reviews] in
                defer { review.isMerging = false }
                do { try await reviews.merge(pull, by: method) } catch {
                    window?.report("Could not merge \(pull.id.label)", (error as? ReviewProblem)?.text ?? error.localizedDescription)
                }
            }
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
