import AppKit
import VibeDiffCore

// MARK: Pull requests

extension ProjectWindowController {
    func setUpReviews() {
        let list = sidebar.reviews
        list.onOpen = { [weak self] in self?.showReview($0.id, $0) }
        list.onLogIn = { [weak self] in
            self?.codeArea.showPanel(true)
            self?.panel.openTerminal(command: "gh auth login")
        }
        fileTabs.onReview = { [weak self] in self?.reviewChanged() }
        model.pullRequestLoader = { [reviews] in try await reviews.load($0) }
        reviewObserver = reviews.observe { [weak self] in self?.showReviewState() }
        watchReviews()
        showReviewState()
    }

    @objc func showReviews(_ sender: Any?) { showSidebar(.reviews) }

    func showReview(_ id: PullRequestID, _ summary: PullRequest? = nil) {
        if fileTabs.review?.id != id {
            let review = PullRequestViewController(id: id, summary: summary, monitor: reviews)
            review.onOpenFile = { [weak self] file in
                self?.model.selection = file
                self?.model.keepSelection()
                self?.code.focus()
            }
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

    /// The pull request on screen, also while one of its files is.
    var shownReview: PullRequestID? { fileTabs.isReviewShown ? fileTabs.review?.id : model.selection?.revision?.pullRequest }

    /// Only what can be seen is asked for often.
    func watchReviews() {
        let isListShown = sidebar.isOpen && sidebar.shown == .reviews
        if sidebar.isOpen { split.showsReviews = isListShown }
        sidebar.reviews.shown = shownReview
        reviews.watch(self, list: isListShown, pull: shownReview)
        if isListShown, repositoryTask == nil, model.root != nil {
            repositoryTask = Task { [weak self, model] in
                guard let found = try? await model.read({ try await $0.gitHubRepositories() }), !Task.isCancelled else { return }
                self?.sidebar.reviews.ownRepositories = found
            }
        }
    }

    private func showReviewState() {
        strip.showWaiting(reviews.inbox?[.waiting].count ?? 0)
        sidebar.reviews.update()
        guard let review = fileTabs.review else { return }
        let title = review.tabTitle
        review.update()
        if review.tabTitle != title { fileTabs.reviewChanged() }
    }

    // MARK: Answering

    private func askAndSend(_ answer: ReviewAnswer, _ text: String, _ pull: PullRequestDetails, from review: PullRequestViewController) {
        // Written and sent with its own button; a review counts for more.
        if answer == .comment { return send(answer, text, pull, from: review) }
        let number = "#\(pull.id.number)", isNew = pull.headCommit != review.seenCommit
        var detail = "\u{201C}\(pull.summary.title)\u{201D}\nin \(pull.id.repository), at commit \(pull.headCommit.prefix(7))."
        if isNew { detail += "\n\nNew commits were pushed since you opened it." }
        detail += "\n\nGitHub shows this as your review, and tells the author." + (text.isEmpty ? "" : "\n\n\(text.prefix(400))")
        ask(answer == .approve ? "Approve \(number)?" : "Request changes to \(number)?", detail, button: answer == .approve ? "Approve" : "Request Changes") {
            $0.send(answer, text, pull, from: review)
        }
    }

    private func send(_ answer: ReviewAnswer, _ text: String, _ pull: PullRequestDetails, from review: PullRequestViewController) {
        review.composer.isSending = true
        let failure = switch answer {
        case .approve: "Could not approve #\(pull.id.number)"
        case .requestChanges: "Could not request changes to #\(pull.id.number)"
        case .comment: "Could not send the comment"
        }
        Task { [weak self, reviews] in
            defer { review.composer.isSending = false }
            do {
                try await reviews.send(answer, text, to: pull.id, commit: pull.headCommit)
                review.composer.clear(text)
            } catch {
                self?.report(failure, (error as? GitHubProblem)?.text ?? error.localizedDescription)
            }
        }
    }
}
