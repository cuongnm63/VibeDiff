import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct ReviewTests {
    private struct Window {
        let fixture = WindowFixture()
        let gh: FakeGitHub
        let monitor: ReviewMonitor
        let controller: ProjectWindowController
        @MainActor var list: ReviewsViewController { controller.sidebar.reviews }
        @MainActor var review: PullRequestViewController? { controller.reviewScreen.review }

        init(_ gh: FakeGitHub, pauses: ReviewMonitor.Pauses = .init(list: .milliseconds(100), open: .milliseconds(100), idle: .seconds(600)), isActive: @escaping () -> Bool = { true }) async {
            self.gh = gh
            fixture.makeRepo(changing: ["a.ts": [3]])
            fixture.git(["remote", "add", "origin", "git@github.com:Shop/coffee.git"])
            let source = ReviewSource(service: .gitHub, host: "github.com", repositories: ["Shop/coffee"])
            monitor = ReviewMonitor(source, pauses: pauses, isActive: isActive, connect: { GitHubClient(repositories: source.repositories, environment: gh.environment) })
            let shared = monitor
            controller = fixture.open(command: nil, reviews: ReviewMonitors(make: { _ in shared }))
            let controller = controller
            #expect(await waitUntil { controller.model.hasList && controller.model.loaded != nil && controller.reviews === shared })
        }

        /// Shows the list and opens number 12.
        func openPull() async {
            controller.showReviews(nil)
            #expect(await waitUntil { list.rows.contains { $0.pull?.id.number == 12 } })
            list.activate(list.rows.firstIndex { $0.pull?.id.number == 12 }!)
            #expect(await waitUntil { review?.details != nil && review?.fileList.arrangedSubviews.count == 3 })
        }
    }

    private let base = String(repeating: "c", count: 40), head = String(repeating: "a", count: 40)

    private func fake(_ more: [String: Any] = [:]) throws -> FakeGitHub {
        let gh = try FakeGitHub()
        let pull = FakeGitHub.pull(12, "Coupons")
        try gh.answer("/requested_reviewers", "{}")
        try gh.answer("--method POST", "{}")
        try gh.answerInbox(waiting: [FakeGitHub.pull(7, "Menu"), pull])
        try gh.answerDetails(FakeGitHub.details(pull, more))
        try gh.answer("/pulls/12/files", "{\"filename\":\"src/cart.ts\",\"status\":\"modified\",\"additions\":1,\"deletions\":1}\n{\"filename\":\"new.ts\",\"status\":\"added\",\"additions\":1,\"deletions\":0}\n")
        try gh.answer("/compare/", base)
        try gh.answer("cart.ts?ref=\(base)", "one\ntwo\n")
        try gh.answer("cart.ts?ref=\(head)", "one\n2\n")
        return gh
    }

    private func texts(_ view: NSView) -> String {
        ([(view as? NSTextField)?.stringValue, (view as? NSButton)?.title, (view as? SideRow)?.accessibilityLabel()] + view.subviews.map(texts)).compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ")
    }

    @Test func nothingIsAskedBeforeTheListIsOpened() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        await pump(0.5)
        #expect(window.gh.calls.isEmpty && window.controller.strip.waiting == 0)
        let width = window.controller.sidebar.view.frame.width
        window.controller.showReviews(nil)
        #expect(await waitUntil { window.controller.strip.waiting == 2 })
        #expect(await waitUntil { window.list.rows.compactMap(\.pull?.id.number) == [7, 12] })
        // Only those of this project are asked for.
        #expect(window.gh.calls("search(query").allSatisfy { $0.components(separatedBy: #"repo:Shop\/coffee"#).count == 4 })
        guard case .pull(_, .waiting, place: nil) = window.list.rows[1] else { Issue.record("\(window.list.rows)"); return }
        #expect(window.controller.strip.buttons[.reviews]?.state == .on && !window.controller.strip.reviewBadge.isHidden)
        #expect(window.controller.reviewScreen.listIsland.frame.width == ReviewScreen.defaultListWidth)
        window.list.activate(0)
        #expect(window.list.rows.count == 1)
        window.controller.showChanges(nil)
        #expect(window.controller.sidebar.view.frame.width == width)
    }

    @Test func whatChangesOnGitHubShowsUpByItself() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review)
        #expect(!texts(review.activity).contains("Looks good"))
        review.composer.textView.insertText("half a sen", replacementRange: NSRange(location: 0, length: 0))
        let files = review.fileList.arrangedSubviews[1], calls = window.gh.calls("/pulls/12/files").count
        let pull = FakeGitHub.pull(12, "Coupons for everyone", ["statusCheckRollup": ["state": "FAILURE"]])
        try window.gh.answerDetails(FakeGitHub.details(pull, ["comments": ["nodes": [["id": "c", "author": ["login": "an"], "body": "Looks good", "createdAt": "2026-12-20T09:00:00Z"]]]]))
        try window.gh.answerInbox(waiting: [pull])
        #expect(await waitUntil { texts(review.activity).contains("Looks good") && window.controller.strip.waiting == 1 })
        #expect(review.titleField.stringValue == "Coupons for everyone")
        #expect(await waitUntil { window.list.rows.count == 2 })
        // What did not change is left alone, and so is what is being typed.
        #expect(review.fileList.arrangedSubviews[1] === files && window.gh.calls("/pulls/12/files").count == calls && review.composer.text == "half a sen")
    }

    @Test func longBranchNamesLeaveTheAuthorOnOneLine() async throws {
        let window = await Window(try fake(["headRefName": String(repeating: "a-very-long-branch-name-", count: 12)]))
        defer { window.fixture.tearDown() }
        await window.openPull()
        window.controller.window?.contentView?.layoutSubtreeIfNeeded()
        let review = try #require(window.review)
        func labels(_ view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap(\.self) + view.subviews.flatMap(labels) }
        let name = try #require(labels(review.view).first { $0.stringValue == "mai" })
        #expect(name.frame.height < 24 && name.frame.width >= name.intrinsicContentSize.width - 1)
    }

    @Test func whatCannotBeSeenIsAskedForRarely() async throws {
        var isActive = true
        let window = await Window(try fake(), isActive: { isActive })
        defer { window.fixture.tearDown() }
        await window.openPull()
        isActive = false
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        await pump(1)
        let calls = window.gh.calls.count
        await pump(1)
        #expect(window.gh.calls.count == calls)
        isActive = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await waitUntil { window.gh.calls.count > calls + 2 })
        window.controller.window?.close()
        await pump(1)
        let last = window.gh.calls.count
        await pump(1)
        #expect(window.gh.calls.count == last)
    }

    @Test func approving() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review), composer = review.composer
        #expect(composer.approveButton.isEnabled && !composer.changesButton.isEnabled && !composer.commentButton.isEnabled)
        composer.textView.insertText(" Thanks ", replacementRange: NSRange(location: 0, length: 0))
        #expect(composer.changesButton.isEnabled && composer.commentButton.isEnabled)

        // Nothing without the second click.
        click(composer.approveButton)
        let sheet = try #require(window.controller.window?.attachedSheet)
        window.controller.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        await pump(0.3)
        #expect(window.gh.calls("--method POST").isEmpty)

        click(composer.approveButton)
        let again = try #require(window.controller.window?.attachedSheet)
        window.controller.window?.endSheet(again, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { !window.gh.calls("--method POST").isEmpty })
        #expect(window.gh.calls("--method POST").count == 1 && window.gh.calls("APPROVE")[0].contains("repos/shop/coffee/pulls/12/reviews"))
        #expect(window.gh.calls("APPROVE")[0].contains(head) && window.gh.calls("APPROVE")[0].contains("\"Thanks\""))
        // GitHub's list still has it as waiting.
        #expect(await waitUntil { window.controller.strip.waiting == 1 && composer.text.isEmpty })
        #expect(window.list.rows.contains { if case .pull(let pull, .reviewing, _) = $0 { pull.id.number == 12 && pull.status(in: .reviewing).text == "Approved by you" } else { false } })
        await pump(0.5)
        #expect(window.controller.strip.waiting == 1)

        try window.gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons", ["viewerLatestReview": ["state": "APPROVED", "commit": ["oid": head]]])))
        #expect(await waitUntil { composer.approveButton.title == "Approved" && !composer.approveButton.isEnabled })
    }

    @Test func aPushInTheMeantimeIsNotApproved() async throws {
        // Nothing is read again by itself.
        let window = await Window(try fake(), pauses: .init(list: .seconds(600), open: .seconds(600), idle: .seconds(600)))
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review)
        try window.gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons"), ["headRefOid": String(repeating: "d", count: 40)]))
        click(review.composer.approveButton)
        window.controller.window?.endSheet(try #require(window.controller.window?.attachedSheet), returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { window.controller.window?.attachedSheet.map { texts($0.contentView!).contains("Nothing was sent") } == true })
        #expect(window.gh.calls("--method POST").isEmpty)
        // It says so also in the pull request, until that was seen.
        #expect(review.newCommits.superview?.isHidden == false && review.composer.approveButton.isEnabled)
        review.sawNewCommits(nil)
        #expect(review.newCommits.superview?.isHidden == true)
    }

    @Test func mergingAsTheRepositoryDoes() async throws {
        let gh = try fake(), open = FakeGitHub.pull(12, "Coupons", ["mergeStateStatus": "CLEAN"])
        try gh.answerDetails(FakeGitHub.details(open), repository: FakeGitHub.merging())
        try gh.answer("/pulls/12/merge", "{}")
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review), button = review.mergeButton
        #expect(!button.isHidden && button.isEnabled && button.title == "Squash and Merge")
        #expect(button.arrowMenu?().items.map(\.title) == ["Squash and Merge", "Merge", "Rebase and Merge"])

        // Nothing without the second click.
        click(button)
        window.controller.window?.endSheet(try #require(window.controller.window?.attachedSheet), returnCode: .alertSecondButtonReturn)
        await pump(0.3)
        #expect(gh.calls("/pulls/12/merge").isEmpty)
        click(button)
        let sheet = try #require(window.controller.window?.attachedSheet)
        #expect(texts(sheet.contentView!).contains("Its commits become one commit on main."))
        window.controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { gh.calls("/pulls/12/merge").count == 1 })
        #expect(gh.calls("/pulls/12/merge")[0].contains("squash") && gh.calls("/pulls/12/merge")[0].contains(head))
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons", ["state": "MERGED"])), repository: FakeGitHub.merging())
        #expect(await waitUntil { button.isHidden })
    }

    @Test func aPushInTheMeantimeIsNotMerged() async throws {
        let gh = try fake(), open = FakeGitHub.pull(12, "Coupons", ["mergeStateStatus": "CLEAN"])
        try gh.answerDetails(FakeGitHub.details(open), repository: FakeGitHub.merging())
        let window = await Window(gh, pauses: .init(list: .seconds(600), open: .seconds(600), idle: .seconds(600)))
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review)
        try gh.answerDetails(FakeGitHub.details(open, ["headRefOid": String(repeating: "d", count: 40)]), repository: FakeGitHub.merging())
        click(review.mergeButton)
        window.controller.window?.endSheet(try #require(window.controller.window?.attachedSheet), returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { window.controller.window?.attachedSheet.map { texts($0.contentView!).contains("Nothing was merged") } == true })
        #expect(gh.calls("/pulls/12/merge").isEmpty)
    }

    @Test func whatCannotBeMergedSaysWhy() async throws {
        let gh = try fake()
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons", ["mergeStateStatus": "DIRTY"])), repository: FakeGitHub.merging(["merge"]))
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review)
        #expect(!review.mergeButton.isEnabled && review.mergeButton.title == "Merge" && review.mergeButton.arrowMenu == nil && texts(review.facts).contains("Conflicts with main"))
        // Who may not merge has no button.
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons")), repository: FakeGitHub.merging(permission: "READ"))
        #expect(await waitUntil { review.mergeButton.isHidden })
    }

    @Test func aCommentIsSentAtOnce() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        await window.openPull()
        let composer = try #require(window.review).composer
        composer.textView.insertText("Why?", replacementRange: NSRange(location: 0, length: 0))
        click(composer.commentButton)
        #expect(await waitUntil { window.gh.calls("--method POST").count == 1 && composer.text.isEmpty })
        #expect(window.gh.calls("--method POST")[0].contains("issues/12/comments") && window.controller.window?.attachedSheet == nil && window.controller.strip.waiting == 2)
        // What fails is kept.
        try window.gh.answer("--method POST", "", errors: "gh: Server Error (HTTP 500)", status: 1)
        composer.textView.insertText("Again", replacementRange: NSRange(location: 0, length: 0))
        click(composer.commentButton)
        #expect(await waitUntil { window.controller.window?.attachedSheet.map { texts($0.contentView!).contains("Server Error") } == true })
        #expect(composer.text == "Again" && window.monitor.drafts[window.review!.id] == "Again")
    }

    @Test(arguments: [(["viewerDidAuthor": true], "your own"), (["state": "MERGED"], "not open")] as [([String: any Sendable], String)])
    func whatCannotBeReviewed(more: [String: any Sendable], hint: String) async throws {
        let window = await Window(try fake(more))
        defer { window.fixture.tearDown() }
        await window.openPull()
        let composer = try #require(window.review).composer
        composer.textView.insertText("Hm", replacementRange: NSRange(location: 0, length: 0))
        #expect(!composer.approveButton.isEnabled && !composer.changesButton.isEnabled && composer.commentButton.isEnabled && composer.hintLabel.stringValue.contains(hint))
    }

    /// The files of the pull request beside the code.
    private func popup(_ controller: ProjectWindowController) -> FilesPopup? { controller.reviewScreen.review?.shownDiff }

    @Test func filesOpenInTheDiffPage() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        let controller = window.controller, tabs = controller.fileTabs, titles = tabs.bar.tabs.map(\.item.title)
        let before = controller.model.selection
        controller.window?.setContentSize(NSSize(width: 1280, height: 700))
        await window.openPull()
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        // The page makes itself narrow, not the list.
        #expect(controller.reviewScreen.listIsland.frame.width == ReviewScreen.defaultListWidth)
        let review = try #require(window.review)
        #expect(controller.isReviewing && tabs.view.isHiddenOrHasHiddenAncestor && controller.codeArea.view.isHiddenOrHasHiddenAncestor && review.page == .overview && review.diffButton.detail == "2")
        (review.fileList.arrangedSubviews[1] as? PullFileRow)?.mouseDown(with: NSEvent())
        let popup = try #require(popup(controller))
        #expect(review.page == .diff && review.diffButton.isSelected && review.composer.isHiddenOrHasHiddenAncestor && !popup.view.isHiddenOrHasHiddenAncestor)
        #expect(await waitUntil { popup.preview.code.headerPath == "src/cart.ts #12" && !popup.preview.code.codeView.rows.isEmpty && popup.list.selectedRow?.id == "src/cart.ts" })
        #expect(popup.list.rows.map { "\($0.name) \($0.trailing)" } == ["cart.ts src", "new.ts "])
        // The chat is beside it, so the list leaves most of the room to the code.
        #expect(await waitUntil { (160..<popup.view.frame.width * 0.45).contains(popup.preview.code.view.frame.minX) })
        // Typing finds a file; choosing another one shows them all again.
        popup.filter.stringValue = "new"
        popup.filter.onChange("new")
        #expect(popup.list.rows.map(\.name) == ["new.ts"])
        #expect(controller.isReviewing && tabs.bar.tabs.map(\.item.title) == titles && controller.model.selection == before)
        #expect(popup.preview.code.codeView.visibleText.contains("2") && window.list.shown == review.id)
        click(review.overviewButton)
        #expect(review.page == .overview && self.popup(controller) == nil && !review.composer.isHiddenOrHasHiddenAncestor)
        // The same files again are the same page.
        review.openFile("src/cart.ts")
        #expect(self.popup(controller) === popup && popup.list.selectedRow?.id == "src/cart.ts" && popup.list.rows.count == 2)
        click(review.reviewButton)
        #expect(review.page == .overview && controller.window?.firstResponder === review.composer.textView)
        // A file belongs to the project, whose screen comes back as it was; the pull request stays for the next time.
        controller.openFile("a.ts", line: nil)
        #expect(!controller.isReviewing && !tabs.view.isHiddenOrHasHiddenAncestor && controller.shownReview == nil && controller.reviewScreen.review === review)
        controller.showReviews(nil)
        #expect(controller.isReviewing && controller.shownReview == review.id)
        controller.closeTab(in: controller.window)
        #expect(controller.reviewScreen.review == nil && controller.shownReview == nil && controller.isReviewing)
    }

    private func talk(_ more: [String: Any] = [:], replies: [(Int, String)] = []) -> [String: Any] {
        func said(_ id: Int, _ text: String) -> [String: Any] { ["fullDatabaseId": String(id), "author": ["login": "an"], "body": text, "createdAt": "2026-12-20T07:00:00Z"] }
        return ["id": "t", "path": "src/cart.ts", "diffSide": "RIGHT", "isResolved": false, "line": 2, "startLine": NSNull(), "comments": ["nodes": ([(5, "Why two?")] + replies).map(said)],
                "code": ["nodes": [["diffHunk": "@@ -1,2 +1,2 @@\n one\n-two\n+2"]]]].merging(more) { $1 }
    }

    private func talks(_ threads: [[String: Any]]) -> [String: Any] {
        ["reviews": ["nodes": [["id": "r", "author": ["login": "an"], "state": "COMMENTED", "body": "One thing", "submittedAt": "2026-12-20T07:00:00Z",
                                 "comments": ["nodes": [["fullDatabaseId": "5", "path": "src/cart.ts", "line": 2, "body": "Why two?"]]]]]], "reviewThreads": ["nodes": threads]]
    }

    @Test func aThreadIsAnsweredAndResolvedOnThePage() async throws {
        let gh = try fake(talks([talk()]))
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review), card = try #require(review.cards["t"])
        #expect(card.isOpen && card.thread.code.map(\.text) == ["one", "two", "2"] && texts(review.activity).contains("One thing") && texts(card).contains("Line 2"))
        #expect(!card.reply.sendButton.isEnabled && card.reply.resolveButton.title == "Resolve")
        card.reply.textView.string = "Because"
        card.reply.textView.didChangeText()
        #expect(card.reply.sendButton.isEnabled && card.reply.resolveButton.title == "Reply & Resolve")
        try gh.answer("resolveReviewThread", FakeGitHub.json(["data": ["sent": ["thread": ["isResolved": true]]]]))
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons"), talks([talk(["isResolved": true], replies: [(6, "Because")])])))
        click(card.reply.resolveButton)
        #expect(await waitUntil { card.thread.isResolved && !card.isSending })
        #expect(gh.calls("/pulls/12/comments/5/replies").count == 1 && gh.calls("resolveReviewThread").count == 1)
        // It closes, and is the same card, with nothing left to send.
        #expect(!card.isOpen && review.cards["t"] === card && card.reply.text.isEmpty && card.thread.comments.count == 2)
        card.toggle(nil)
        #expect(card.isOpen && card.reply.resolveButton.title == "Reopen")
    }

    @Test func whatCannotBeSentStays() async throws {
        let gh = try fake(talks([talk(["line": NSNull(), "originalLine": 7])]))
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        await window.openPull()
        let card = try #require(window.review?.cards["t"])
        #expect(card.thread.isOutdated && texts(card).contains("Outdated") && texts(card).contains("Line 7") && window.review?.details?.threads.isEmpty == true)
        try gh.answer("--method POST", "", errors: "gh: Not Found (HTTP 404)", status: 1)
        card.reply.textView.string = "Because"
        card.reply.textView.didChangeText()
        click(card.reply.sendButton)
        #expect(await waitUntil { texts(card).contains("Not Found") && !card.isSending })
        #expect(card.reply.text == "Because" && window.monitor.threadDrafts["t"] == "Because")
    }

    @Test func theOpenChatStaysBesideThePullRequest() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        let controller = window.controller, chat = controller.chat, side = controller.split.sideItem
        let width = controller.rightPane.view.frame.width
        await window.openPull()
        let review = try #require(window.review)
        #expect(controller.chat === chat && !controller.rightPane.view.isHiddenOrHasHiddenAncestor && controller.rightPane.view.frame.width == width)
        click(review.claudeButton)
        #expect(controller.isReviewing && controller.chat === chat && controller.focusedArea == .chat && controller.rightPane.chats.count == 1)
        #expect(ClaudeMention.pullRequest(try #require(review.details)) == "Review pull request #12 \u{201C}Coupons\u{201D} (coupon into main), https://github.com/shop/coffee/pull/12 ")
        controller.showChanges(nil)

        // Hidden beside the project, it is there only for the pull requests, unless it is used.
        side.isCollapsed = true
        controller.showReviews(nil)
        #expect(!side.isCollapsed && WindowLayoutStore(storage: window.fixture.storage).sideCollapsed)
        controller.showChanges(nil)
        #expect(side.isCollapsed)
        controller.showReviews(nil)
        controller.showSidePane(nil)
        controller.showProject()
        #expect(!side.isCollapsed && !WindowLayoutStore(storage: window.fixture.storage).sideCollapsed)
    }

    @Test func thePageHasOneOrTwoColumns() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        let controller = window.controller
        await window.openPull()
        controller.split.sideItem.isCollapsed = true
        let review = try #require(window.review)
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        controller.window?.setContentSize(NSSize(width: 1500, height: 800))
        #expect(await waitUntil { controller.window?.contentView?.layoutSubtreeIfNeeded(); return review.facts.isColumn && frame(review.facts).minX > frame(review.titleField).maxX })
        // Without room for both, the facts are between the title and the description.
        controller.window?.setContentSize(NSSize(width: 1000, height: 800))
        #expect(await waitUntil {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            return !review.facts.isColumn && frame(review.facts).maxY < frame(review.titleField).minY && frame(review.body).maxY < frame(review.fileList).minY
        })
    }

    @Test func approvedOnesStayInTheList() async throws {
        let gh = try fake()
        try gh.answerInbox(reviewing: [("APPROVED", 20), ("COMMENTED", 22)].map { FakeGitHub.pull($0.1, "Seen", ["viewerLatestReview": ["state": $0.0]]) })
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        window.controller.showReviews(nil)
        #expect(await waitUntil { window.list.rows.compactMap(\.pull?.id.number).sorted() == [20, 22] })
    }

    @Test func severalPeopleAreAskedForAReview() async throws {
        let gh = try fake(["viewerDidAuthor": true])
        try gh.answer("/assignees", "mai\nlinh\nan\nbinh\nchi\n")
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review)
        #expect(texts(review.facts).contains("Add, Ask more people"))
        review.pickReviewers()
        let picker = try #require(review.picker?.contentViewController as? ReviewerPicker)
        // Not the author, and not who is asked already.
        #expect(await waitUntil { picker.list.rows.map(\.name) == ["an", "binh", "chi"] } && !picker.sendButton.isEnabled)
        picker.list.onCheck("chi")
        picker.field.stringValue = "bi"
        picker.field.onChange("bi")
        #expect(picker.list.rows.map(\.name) == ["binh"])
        // Return takes the one that was found.
        #expect(picker.field.onCommand(#selector(NSResponder.insertNewline(_:))) && picker.list.rows.count == 3)
        #expect(picker.chosen.map(\.name) == ["chi", "binh"] && picker.sendButton.title.contains("2 People") && gh.calls("requested_reviewers").isEmpty)

        try gh.answer("/requested_reviewers", "", errors: "gh: Reviews may only be requested from collaborators. (HTTP 422)", status: 1)
        click(picker.sendButton)
        #expect(await waitUntil { picker.message.contains("collaborators") && picker.sendButton.isEnabled })
        try gh.answer("/requested_reviewers", "{}")
        click(picker.sendButton)
        #expect(await waitUntil { review.picker?.isShown == false })
        let call = try #require(gh.calls("requested_reviewers").last)
        #expect(call.contains("repos/shop/coffee/pulls/12/requested_reviewers --method POST") && call.contains(#"{"reviewers":["chi","binh"]}"#))
    }

    @Test func aTeamIsAskedLikeAPerson() async throws {
        let gh = try fake(["viewerDidAuthor": true])
        try gh.answer("/assignees", "mai\nlinh\nan\n")
        try gh.answerTeams([("dev-front-end", "dev-front-end", ["shop/coffee"])])
        try gh.answer("/requested_reviewers", "{}")
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        await window.openPull()
        let review = try #require(window.review)
        review.pickReviewers()
        let picker = try #require(review.picker?.contentViewController as? ReviewerPicker)
        #expect(await waitUntil { picker.list.rows.map(\.name) == ["dev-front-end", "an"] })
        #expect(picker.list.rows[0].symbol == "person.2" && picker.list.rows[0].trailing == "Team" && picker.field.placeholderString == "Find a person or a team")
        picker.field.stringValue = "front"
        picker.field.onChange("front")
        #expect(picker.field.onCommand(#selector(NSResponder.insertNewline(_:))))
        picker.list.onCheck("an")
        #expect(picker.chosen.map(\.name) == ["dev-front-end", "an"] && picker.sendButton.title == "Ask 2 Reviewers for a Review")
        click(picker.sendButton)
        #expect(await waitUntil { review.picker?.isShown == false })
        let call = try #require(gh.calls("requested_reviewers").last)
        #expect(call.contains(#""team_reviewers":["dev-front-end"]"#) && call.contains(#""reviewers":["an"]"#))
    }

    @Test func onlyForTheUsersOwn() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        await window.openPull()
        #expect(!texts(try #require(window.review).facts).contains("Ask more people"))
    }

    @Test func aDraftSurvivesAnotherPullRequest() async throws {
        let window = await Window(try fake())
        defer { window.fixture.tearDown() }
        await window.openPull()
        let first = try #require(window.review)
        first.composer.textView.insertText("Later", replacementRange: NSRange(location: 0, length: 0))
        window.list.activate(1)
        #expect(window.review !== first && window.review?.pullTitle == "Menu" && window.review?.composer.text == "")
        // That one cannot be read.
        #expect(await waitUntil { window.review.map { texts($0.view).contains("Not Found") } == true })
        window.list.activate(2)
        #expect(window.review?.composer.text == "Later")
    }

    // MARK: Comments on lines

    private func thread(_ id: String, line: Any, side: String = "RIGHT", resolved: Bool = false, _ said: [(Int, String)]) -> [String: Any] {
        ["id": id, "path": "src/cart.ts", "diffSide": side, "isResolved": resolved, "line": line, "startLine": NSNull(), "comments": ["nodes": said.map {
            ["fullDatabaseId": String($0.0), "author": ["login": "an"], "body": $0.1, "createdAt": "2026-12-20T09:00:00Z"]
        }]]
    }

    private func openCart(_ window: Window) async throws -> CodeView {
        await window.openPull()
        (try #require(window.review).fileList.arrangedSubviews[1] as? PullFileRow)?.mouseDown(with: NSEvent())
        let code = try #require(popup(window.controller)).preview.code
        #expect(await waitUntil { code.headerPath == "src/cart.ts #12" && code.codeView.rows.count == 3 && code.codeView.comments != nil })
        return code.codeView
    }

    /// Like a click at the left of a row.
    private func comment(_ view: CodeView, row: Int) throws {
        guard case .comment(let key, let area) = view.spot(at: NSPoint(x: 6, y: view.top(ofRow: row) + 4)) else { throw ReviewProblem.failed("no comment in row \(row)") }
        view.onComment?(key, area)
    }

    private func popover(_ window: Window) -> ThreadViewController? {
        window.controller.threadPopover.flatMap { $0.isShown ? $0.contentViewController as? ThreadViewController : nil }
    }

    @Test func aCommentOnALine() async throws {
        let gh = try fake()
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        let view = try await openCart(window)
        #expect(view.comments?.lines.isEmpty == true)
        try comment(view, row: 2)
        let box = try #require(popover(window))
        #expect(box.comments.isEmpty && !box.sendButton.isEnabled && texts(box.view).contains("cart.ts, line 2"))
        box.textView.insertText("Why two?", replacementRange: NSRange(location: 0, length: 0))

        // A failure keeps the text.
        try gh.answer("--method POST", "", errors: "gh: Validation Failed (HTTP 422)", status: 1)
        click(box.sendButton)
        #expect(await waitUntil { box.errorLabel.stringValue.contains("Validation Failed") && !box.isSending })
        #expect(box.text == "Why two?" && popover(window) === box)

        try gh.answer("--method POST", "{}")
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons"), ["reviewThreads": ["nodes": [thread("t", line: 2, [(5, "Why two?")])]]]))
        click(box.sendButton)
        #expect(await waitUntil { popover(window) == nil && view.comments?.lines == [.init(side: .new, line: 1): false] })
        let call = try #require(gh.calls("--method POST").last)
        #expect(call.contains("repos/shop/coffee/pulls/12/comments") && call.contains(head) && call.contains("Why two?") && call.contains("\"line\":2") && call.contains("\"RIGHT\"") && !call.contains("start_line"))
        #expect(window.monitor.lineDrafts.isEmpty && window.controller.window?.attachedSheet == nil)
    }

    @Test func anAnswerToAThread() async throws {
        let gh = try fake(["reviewThreads": ["nodes": [thread("old", line: 2, side: "LEFT", resolved: true, [(4, "Was this right?")]), thread("t", line: 2, [(5, "Why two?"), (6, "Because")]), thread("gone", line: NSNull(), [(9, "Elsewhere")])]]])
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        let view = try await openCart(window)
        #expect(view.comments?.lines == [.init(side: .old, line: 1): true, .init(side: .new, line: 1): false])
        try comment(view, row: 2)
        let box = try #require(popover(window))
        #expect(box.comments.map(\.body) == ["Why two?", "Because"] && box.sendButton.title == "Reply")
        box.textView.insertText("Thanks", replacementRange: NSRange(location: 0, length: 0))
        // What others say in the meantime appears, and the text stays.
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons"), ["reviewThreads": ["nodes": [thread("t", line: 2, [(5, "Why two?"), (6, "Because"), (7, "Fixed")])]]]))
        #expect(await waitUntil { box.comments.count == 3 })
        #expect(box.text == "Thanks")
        click(box.sendButton)
        #expect(await waitUntil { popover(window) == nil })
        #expect(gh.calls("--method POST").count == 1 && gh.calls("--method POST")[0].contains("pulls/12/comments/5/replies"))
    }

    @Test func aRemovedLineAndAClosedBox() async throws {
        let gh = try fake()
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        let view = try await openCart(window)
        try comment(view, row: 1)
        let box = try #require(popover(window))
        #expect(texts(box.view).contains("removed line 2"))
        box.textView.insertText("Later", replacementRange: NSRange(location: 0, length: 0))
        click(box.cancelButton)
        #expect(popover(window) == nil)
        // Another line has its own text.
        try comment(view, row: 2)
        #expect(popover(window)?.text == "")
        try comment(view, row: 1)
        let again = try #require(popover(window))
        #expect(again.text == "Later")
        click(again.sendButton)
        #expect(await waitUntil { popover(window) == nil })
        #expect(gh.calls("--method POST").first?.contains("\"LEFT\"") == true)
    }

    @Test func linesOfAnEarlierCommitTakeNoComments() async throws {
        let gh = try fake(["reviewThreads": ["nodes": [thread("t", line: 2, [(5, "Why two?")])]]])
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        let view = try await openCart(window)
        try gh.answerDetails(FakeGitHub.details(FakeGitHub.pull(12, "Coupons"), ["headRefOid": String(repeating: "d", count: 40), "reviewThreads": ["nodes": [thread("t", line: 1, [(5, "Why two?")])]]]))
        #expect(await waitUntil { view.comments?.lines.isEmpty == true })
        try comment(view, row: 2)
        #expect(popover(window) == nil && window.controller.linkHint != nil)
    }

    @Test func onlyLinesNearAChangeOfAPullRequest() async throws {
        let gh = try fake()
        try gh.answer("cart.ts?ref=\(base)", (1...20).map { "line \($0)\n" }.joined())
        try gh.answer("cart.ts?ref=\(head)", (1...20).map { $0 == 10 ? "new\n" : "line \($0)\n" }.joined())
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        let controller = window.controller, own = controller.code.codeView
        #expect(await waitUntil { own.diff != nil })
        #expect(own.comments == nil && own.commentSpace == 0)
        let plain = own.gutterWidth
        await window.openPull()
        (try #require(window.review).fileList.arrangedSubviews[1] as? PullFileRow)?.mouseDown(with: NSEvent())
        let code = try #require(popup(controller)).preview.code, view = code.codeView
        #expect(await waitUntil { view.comments != nil && view.diff?.new.count == 20 })
        #expect(view.commentableRanges == [6..<13] && view.gutterWidth > plain)
        let lines = view.rows.indices.compactMap { row -> Int? in
            if case .comment(let key, _) = view.spot(at: NSPoint(x: 6, y: view.top(ofRow: row) + 4)), key.side == .new { key.line } else { nil }
        }
        #expect(lines == Array(6..<13))
        // A selection is commented on as a whole, but only near one change.
        func select(_ lines: ClosedRange<Int>) throws {
            let rows = try [lines.lowerBound, lines.upperBound].map { try #require(view.row(showing: .init(side: .new, line: $0 - 1), in: view.selectionColumn.side)) }
            (view.anchor, view.head) = (.init(row: rows[0], utf16Offset: 0), .init(row: rows[1], utf16Offset: 2))
        }
        try select(11...13)
        #expect(view.commentedLines(at: .init(side: .new, line: 11)) == 11...13 && view.commentedLines(at: .init(side: .new, line: 6)) == 7...7)
        let spot = try #require(view.selectionToComment)
        controller.openThread(at: spot.key, area: spot.area)
        let box = try #require(popover(window))
        #expect(texts(box.view).contains("lines 11\u{2013}13"))
        box.textView.insertText("All of it", replacementRange: NSRange(location: 0, length: 0))
        click(box.sendButton)
        #expect(await waitUntil { popover(window) == nil })
        #expect(gh.calls("--method POST").last?.contains("\"start_line\":11") == true)
        // Split mode has the strip in both halves, and an unchanged line is the same one in both.
        code.mode = .split
        #expect(await waitUntil { view.mode == .split })
        let row = try #require(view.row(showing: .init(side: .new, line: 7), in: .old))
        let keys = view.columns.map { view.commentSpot(row, in: $0)?.key }
        #expect(keys == [.init(side: .new, line: 7), .init(side: .new, line: 7)])
        code.mode = .unified
        // The project's own code has none of it.
        #expect(own.comments == nil && own.gutterWidth == plain)
    }

    @Test func withoutALogin() async throws {
        let gh = try FakeGitHub()
        try gh.answer("graphql", "", errors: "To get started with GitHub CLI, please run:  gh auth login", status: 4)
        let window = await Window(gh)
        defer { window.fixture.tearDown() }
        window.controller.showReviews(nil)
        #expect(await waitUntil { window.list.actionButton.title == "Log In" && !window.list.actionButton.isHidden })
        // After the login in the terminal the list comes by itself.
        try gh.answer("graphql", FakeGitHub.json(["data": ["viewer": ["login": "linh"], "waiting": ["nodes": [FakeGitHub.pull(12, "Coupons")]], "reviewing": ["nodes": []], "own": ["nodes": []]]]))
        #expect(await waitUntil { window.list.rows.count == 2 && window.list.actionButton.isHidden })
        // An old list stays next to a problem.
        try gh.answer("graphql", "", errors: "error connecting to api.github.com", status: 1)
        #expect(await waitUntil { window.list.noteLabel.stringValue.contains("cannot be reached") && !window.list.noteLabel.isHidden })
        #expect(window.list.rows.count == 2)
    }

    @Test func withoutGh() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        controller.showReviews(nil)
        #expect(await waitUntil { controller.sidebar.reviews.messageLabel.stringValue.contains("brew install gh") })
        #expect(controller.sidebar.reviews.actionButton.title == "Try Again")
    }

    // MARK: Other services

    private func open(_ fixture: WindowFixture, remote: String, _ monitors: ReviewMonitors) async -> ProjectWindowController {
        fixture.makeRepo(changing: ["a.ts": [3]])
        fixture.git(["remote", "add", "origin", remote])
        let controller = fixture.open(command: nil, reviews: monitors)
        #expect(await waitUntil { controller.model.hasList && controller.sidebar.reviews.isReady })
        return controller
    }

    private let fast = ReviewMonitor.Pauses(list: .milliseconds(100), open: .milliseconds(100), idle: .seconds(600))

    @Test func aProjectOnGitLab() async throws {
        let fixture = WindowFixture(), glab = try FakeGitHub("glab")
        defer { fixture.tearDown() }
        try glab.answer("reviewRequestedMergeRequests", FakeGitLab.inbox(asked: [FakeGitLab.row(12, "Coupons")]))
        try glab.answer("discussions(last", FakeGitLab.details(FakeGitLab.row(12, "Coupons")))
        try glab.answer("diffStats {", #"{"data":{"project":{"mergeRequest":{"diffStats":[]}}}}"#)
        try glab.answer("merge_requests/12/diffs", #"{"new_path":"src/cart.ts","old_path":"src/cart.ts","new_file":false,"renamed_file":false,"deleted_file":false}"#)
        try glab.answer("raw?ref=\(base)", "one\ntwo\nthree\n")
        try glab.answer("raw?ref=\(head)", "zero\none\ntwo\n3\n")
        try glab.answer("--method POST", "{}")
        let controller = await open(fixture, remote: "git@gitlab.example.com:shop/web/coffee.git", ReviewMonitors(make: { source in
            ReviewMonitor(source, pauses: self.fast, isActive: { true }, connect: { GitLabClient(host: source.host, environment: glab.environment) })
        }))
        #expect(controller.strip.service == .gitLab && controller.strip.buttons[.reviews]?.toolTip == "Merge Requests (\u{2318}3)" && controller.project.reviewService == .gitLab)
        controller.showReviews(nil)
        let list = controller.sidebar.reviews
        #expect(await waitUntil { list.rows.count == 2 && controller.strip.waiting == 1 })
        #expect(list.titleLabel.stringValue == "Merge Requests" && glab.calls.allSatisfy { $0.contains("--hostname gitlab.example.com") })
        guard case .pull(_, .waiting, place: nil) = list.rows[1] else { Issue.record("\(list.rows)"); return }
        list.activate(1)
        let review = try #require(controller.reviewScreen.review)
        #expect(await waitUntil { review.details != nil && review.fileList.arrangedSubviews.count == 2 })
        #expect(texts(review.stateBar).contains("coffee!12") && review.moreMenu().items.first?.title == "Open on GitLab")

        click(review.composer.approveButton)
        let sheet = try #require(controller.window?.attachedSheet)
        #expect(texts(sheet.contentView!).contains("Approve !12?") && texts(sheet.contentView!).contains("GitLab shows this"))
        controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { !glab.calls("/approve").isEmpty && controller.strip.waiting == 0 })
        #expect(glab.calls("/approve")[0].contains(head))

        (review.fileList.arrangedSubviews[1] as? PullFileRow)?.mouseDown(with: NSEvent())
        let code = try #require(popup(controller)).preview.code, view = code.codeView
        #expect(await waitUntil { code.headerPath == "src/cart.ts !12" && view.comments != nil && view.diff?.new.count == 4 })
        // An unchanged line has a number in both versions.
        try comment(view, row: 2)
        let box = try #require(controller.threadPopover?.contentViewController as? ThreadViewController)
        box.textView.insertText("Why?", replacementRange: NSRange(location: 0, length: 0))
        click(box.sendButton)
        #expect(await waitUntil { controller.threadPopover?.isShown == false })
        let call = try #require(glab.calls("/discussions --method POST").last)
        #expect(call.contains("\"new_line\":3") && call.contains("\"old_line\":2"))
    }

    @Test func aProjectOnBitbucket() async throws {
        let fixture = WindowFixture(), curl = try FakeGitHub("curl"), folder = try TemporaryFolder()
        defer { fixture.tearDown() }
        let file = folder.url.appendingPathComponent("test.keychain-db").path
        try makeKeychain(file)
        let store = KeychainToken(name: "VibeDiff test", keychain: file), good = "ATATT" + UUID().uuidString
        try curl.answerHTTP("/2.0/user?", FakeGitHub.json(FakeBitbucket.person("linh")))
        try curl.answerHTTP("state%3D%22OPEN%22", FakeBitbucket.page([FakeBitbucket.pull(12, "Coupons")]))
        try curl.answerHTTP("state%3D%22MERGED%22", FakeBitbucket.page([]))
        try curl.answerHTTP("/pullrequests/12?", FakeGitHub.json(FakeBitbucket.pull(12, "Coupons")))
        try curl.answerHTTP("/comments?", FakeBitbucket.page([]))
        try curl.answerHTTP("/statuses", FakeBitbucket.page([]))
        try curl.answerHTTP("/merge-base/", "{\"hash\":\"cccc\"}")
        try curl.answerHTTP("/diffstat", FakeBitbucket.page([["old": ["path": "a.ts"], "new": ["path": "a.ts"], "lines_added": 5, "lines_removed": 2]]))
        let controller = await open(fixture, remote: "git@bitbucket.org:shop/coffee.git", ReviewMonitors(bitbucketToken: store, check: { if $0 != good { throw ReviewProblem.notLoggedIn(.bitbucket) } }, make: { source in
            ReviewMonitor(source, pauses: self.fast, isActive: { true }, connect: {
                await store.read().map { BitbucketClient(repositories: source.repositories, token: $0, environment: curl.environment, executable: curl.executable) }
            })
        }))
        #expect(controller.strip.service == .bitbucket)
        controller.showReviews(nil)
        let list = controller.sidebar.reviews
        #expect(await waitUntil { list.actionButton.title == "Log In\u{2026}" && !list.actionButton.isHidden })

        func paste(_ token: String) throws {
            click(list.actionButton)
            let sheet = try #require(controller.window?.attachedSheet)
            func field(_ view: NSView) -> NSSecureTextField? { view as? NSSecureTextField ?? view.subviews.lazy.compactMap(field).first }
            try #require(field(sheet.contentView!)).stringValue = token
            controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
        try paste("ATATTwrong")
        #expect(await waitUntil { controller.window?.attachedSheet.map { texts($0.contentView!).contains("does not accept this token") } == true })
        controller.window?.endSheet(try #require(controller.window?.attachedSheet), returnCode: .alertFirstButtonReturn)
        #expect(await store.read() == nil && curl.calls.isEmpty)
        #expect(await waitUntil { controller.window?.attachedSheet == nil })
        try paste(" \(good)\n")
        #expect(await waitUntil { list.rows.count == 2 && controller.strip.waiting == 1 })
        list.activate(1)
        let review = try #require(controller.reviewScreen.review)
        // Bitbucket tells the numbers only with the files.
        #expect(await waitUntil { review.details?.additions == 5 && (review.fileList.arrangedSubviews.last as? PullFileRow)?.file.file.path == "a.ts" })
        #expect(review.composer.approveButton.isEnabled)
    }

    /// Without remotes nothing says what belongs to the project.
    @Test func aProjectWithoutRemotesListsThemAll() async throws {
        let fixture = WindowFixture(), gh = try fake()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.ts": [3]])
        let controller = fixture.open(command: nil, reviews: ReviewMonitors(make: { source in
            ReviewMonitor(source, pauses: self.fast, isActive: { true }, connect: { GitHubClient(repositories: source.repositories, environment: gh.environment) })
        }))
        controller.showReviews(nil)
        let list = controller.sidebar.reviews
        #expect(await waitUntil { list.rows.count == 3 })
        guard case .pull(_, .waiting, place: "shop/coffee") = list.rows[1] else { Issue.record("\(list.rows)"); return }
        #expect(gh.calls("search(query").allSatisfy { !$0.contains("repo:") })
    }

    @Test func theRemotesCanChange() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = await open(fixture, remote: "git@github.com:shop/coffee.git", ReviewMonitors())
        #expect(controller.strip.service == .gitHub)
        fixture.git(["remote", "set-url", "origin", "git@bitbucket.org:shop/coffee.git"])
        controller.showReviews(nil)
        #expect(await waitUntil { controller.strip.service == .bitbucket && controller.reviews.source.repositories == ["shop/coffee"] })
        #expect(controller.sidebar.reviews.monitor === controller.reviews)
    }

    @Test func thePollerAsksLessAfterFailures() async {
        var runs = 0, succeeds = false
        let poller = Poller(pause: { .milliseconds(50) }, work: { runs += 1; return succeeds })
        poller.plan()
        await pump(1)
        let failed = runs
        #expect(failed >= 2 && failed <= 5)
        succeeds = true
        poller.runNow()
        #expect(await waitUntil { runs > failed + 5 })
        poller.stop()
        await pump(0.2)
        let last = runs
        await pump(0.3)
        #expect(runs == last)
    }

    @Test(arguments: [
        ("a <!-- note\nmore --> b", "a  b"), ("- [ ] one\n- [x] two", "- \u{2610} one\n- \u{2611} two"), ("<details><summary>More</summary>\ntext</details>", "**More**\n\n\ntext"),
        ("x<br>y", "x\ny"), ("<img width=\"3\" alt=\"A cup\" src=\"https://example.com/a.png\">", "[A cup]"), ("```html\n<p>kept</p>\n```\n<p>not</p>", "```html\n<p>kept</p>\n```\nnot"),
        ("a < b && c > d", "a < b && c > d"), ("Array<string>", "Array<string>"),
    ]) func theTextsOfAService(source: String, clean: String) { #expect(ReviewText.clean(source) == clean) }

    @Test func ages() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let seconds: [Double] = [30, 90, 7200, 432_000, 6_048_000, 69_120_000, -50]
        let ages = seconds.map { ReviewLook.age(now.addingTimeInterval(-$0), now: now) }
        #expect(ages == ["now", "1m", "2h", "5d", "2mo", "2y", "now"])
    }
}
