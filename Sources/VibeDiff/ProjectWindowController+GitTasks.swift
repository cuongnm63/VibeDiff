import AppKit
import VibeDiffCore

// MARK: Pull, submodules, branches, stashes, and what is done with a commit

extension ProjectWindowController {
    var hasSubmodules: Bool { model.root.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".gitmodules").path) } ?? false }

    // MARK: Pull

    @objc func pull(_ sender: Any?) {
        dropdown?.close()
        run("Could not pull") {
            let submodules = (try? await $0.model.read { try await $0.submodules() }) ?? []
            $0.askToPull(try await $0.model.read { try await $0.pullChoices() }, submodules.filter { $0.head != nil }.map(\.path))
        }
    }

    private func askToPull(_ choices: PullChoices, _ submodules: [String]) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        var isFetching = false
        let content = PullSheet(choices, name: model.repositoryName, submodules: submodules, warning: hasRunningCommand ? "\(busyText) in this folder. Pulling changes the files under it." : "",
                                load: { [model] place in try await model.read { try await $0.repository(place).pullChoices() } },
                                fetch: { [model] place, remote in
                                    isFetching = true
                                    defer { isFetching = false }
                                    try await model.git(.checking, in: place) { try await $0.fetch(remote, environment: $1, stopper: $2) }
                                },
                                count: { [model] place, source in try await model.read { try await $0.repository(place).counts(source) } })
        let sheet = NSWindow(contentViewController: content)
        sheet.styleMask = [.titled]
        sheet.appearance = window.appearance
        content.onDone = { [weak self, weak sheet] source in
            // It keeps the sheet's content, which knows what was fetched, until the pull is through.
            content.onDone = { _ in }
            guard let self else { return }
            if let sheet { self.window?.endSheet(sheet) }
            guard let source else { return isFetching ? model.stopActivity() : () }
            run("Could not pull") { controller in
                if let remote = source.remote { try await content.fetched(remote) }
                let plan = try await controller.model.git(.pulling, in: content.place) { try await $0.pullPlan(from: source, environment: $1, stopper: $2) }
                try await controller.pull(plan, in: content.place, options: content.options)
            }
        }
        window.beginSheet(sheet)
        sheet.makeFirstResponder(content.branchField)
    }

    /// `place`: the path of a submodule.
    func pull(in place: String?) {
        run("Could not pull") { controller in
            try await controller.pull(try await controller.model.git(.pulling, in: place) { try await $0.pullPlan(environment: $1, stopper: $2) }, in: place)
        }
    }

    private func pull(_ plan: PullPlan, in place: String?, options: Set<PullOption> = []) async throws {
        guard plan.behind > 0 else { return try await finishPull(place, .upToDate, "Up to date") }
        let news = "Pulled \(Self.commits(plan.behind))"
        // Without commits of one's own there is nothing to put on top.
        if plan.ahead == 0 || plan.branch == nil || !options.isEmpty && !options.contains(.rebase) {
            let isOpen = options.contains(.squash) || options.contains(.noCommit) && (plan.ahead > 0 || options.contains(.alwaysMerge))
            return try await finishPull(place, try await merge(plan, in: place, options: options), isOpen ? "Pulled, not committed yet" : news)
        }
        if options.contains(.rebase) { return try await finishPull(place, try await rebase(plan, in: place), news) }
        askHowToPull(plan, place, news)
    }

    private func merge(_ plan: PullPlan, in place: String?, options: Set<PullOption> = []) async throws -> GitResult {
        try await model.git(.merging, in: place) { git, environment, _ in
            if plan.branch == nil { return try await git.moveForward(to: plan.upstream, environment: environment) }
            return try await git.merge(plan.upstream, into: plan.branch, options: options, environment: environment)
        }
    }

    private func rebase(_ plan: PullPlan, in place: String?) async throws -> GitResult {
        try await model.git(.rebasing, in: place) { git, environment, _ in try await git.rebase(onto: plan.upstream, current: plan.branch, environment: environment) }
    }

    private func askHowToPull(_ plan: PullPlan, _ place: String?, _ news: String) {
        guard let window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = "\(plan.branch ?? "") and \(plan.upstream.name) both have new commits"
        alert.informativeText = "\(Self.commits(plan.behind)) there, \(Self.commits(plan.ahead)) of yours here.\n\nMerge joins them with a commit of its own. Rebase puts yours on top of theirs."
        let choices = plan.prefersRebase ? ["Rebase", "Merge"] : ["Merge", "Rebase"]
        choices.forEach { alert.addButton(withTitle: $0) }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard choices.indices.contains(index), let self else { return }
            run("Could not pull") { controller in
                let result = choices[index] == "Merge" ? try await controller.merge(plan, in: place) : try await controller.rebase(plan, in: place)
                try await controller.finishPull(place, result, news)
            }
        }
    }

    private func finishPull(_ place: String?, _ result: GitResult, _ news: String) async throws {
        if case .stopped = result { return show(result, done: news, in: place) }
        let problems = try await model.git(.updatingSubmodules, in: place) { git, environment, stopper in
            git.hasSubmodules ? try await git.pullSubmodules(environment: environment, stopper: stopper) : []
        }
        if problems.isEmpty { note(news) } else { report("Pulled, but not all submodules", problems.joined(separator: "\n\n")) }
    }

    // MARK: Submodules

    /// Every submodule with its branch; a click shows the branches it has.
    @objc func showSubmodules(_ sender: Any?) {
        dropdown?.close()
        let list = FilterListView(twoLines: false, label: "Submodules")
        list.emptyText = "Loading\u{2026}"
        var found: [Submodule] = []
        func submodule(_ row: FilterListView.Row) -> Submodule? { found.first { BranchRows.submodulePrefix + $0.path == row.id } }
        list.onChoose = { [weak self] row in
            self?.dropdown?.close()
            if let self, let chosen = submodule(row) { choose(chosen) }
        }
        list.onMenu = { [weak self] row in submodule(row).flatMap { self?.menu(for: $0) } }
        list.onSide = { [weak self] row in submodule(row).flatMap { self?.side(for: $0) } }
        Task { [weak self, weak list] in
            do {
                found = try await self?.model.read { try await $0.submodules() } ?? []
                list?.emptyText = "No submodules"
            } catch { list?.emptyText = Self.message(error) }
            list?.rows = BranchRows.submodules(found)
            if let new = try? await self?.model.read({ await $0.newInSubmodules(found) }) { list?.rows = BranchRows.submodules(found, new: new) }
        }
        open(list, below: branchButton, actions: [MenuAction("Update Submodules") { [weak self] in self?.updateSubmodules(nil) }])
    }

    func choose(_ submodule: Submodule) {
        dropdown?.close()
        if let head = submodule.head { showBranches(of: submodule.path, head: head) } else { updateSubmodules(nil) }
    }

    func menu(for submodule: Submodule) -> NSMenu? {
        let first = submodule.head == nil ? "Download" : "Branches\u{2026}"
        return MenuAction.menu(([MenuAction(first) { [weak self] in self?.choose(submodule) }] + (submodule.head == nil ? [] : submoduleActions(submodule.path))).map { item in
            MenuAction(item.title) { [weak self] in self?.dropdown?.close(); item.choose(nil) }
        })
    }

    /// Its branches, below what else can be done with it: a click switches, the right button shows the rest.
    func side(for submodule: Submodule) -> (actions: NSMenu, list: FilterListView)? {
        guard let head = submodule.head else { return nil }
        let place = submodule.path, list = FilterListView(twoLines: false, label: "Branches of \(place)")
        list.marksOnlyPointed = true
        list.emptyText = "Loading\u{2026}"
        var branches: [Branch] = [], dates: [String: String] = [:], new: [String: Int] = [:], open: [String: Bool] = [:]
        func branch(_ row: FilterListView.Row) -> Branch? { branches.first { $0.reference == row.id } }
        func show(_ list: FilterListView?) {
            list?.rows = BranchRows.flat(branches, head: head, dates: dates, new: new)
            list?.tree = BranchRows.tree(branches, head: head, dates: dates, new: new, open: open)
        }
        list.onToggle = { [weak list] row in
            open[row.id] = row.isOpen == false
            show(list)
        }
        list.onChoose = { [weak self] row in
            guard let self, !row.isCurrent, let chosen = branch(row) else { return }
            // The local branch of this name is at another commit: that one is switched to, not this one.
            if chosen.hasLocal { menu(for: chosen, isCurrent: false, in: place)?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil); return }
            dropdown?.close()
            askAndSwitch(to: chosen, in: place)
        }
        list.contextMenu = { [weak self] row in
            guard let menu = branch(row).flatMap({ self?.menu(for: $0, isCurrent: row.isCurrent, in: place) }) else { return [] }
            return menu.items.compactMap { $0.isSeparatorItem ? .separator : $0.representedObject as? MenuAction }
        }
        Task { [weak self, weak list] in
            do {
                branches = try await self?.model.read { try await $0.repository(place).branches() } ?? []
                list?.emptyText = "No branches yet"
            } catch {
                list?.emptyText = Self.message(error)
            }
            let formatter = RelativeDateTimeFormatter()
            for branch in branches { dates[branch.reference] = formatter.localizedString(for: branch.date, relativeTo: .now) }
            show(list)
            new = (try? await self?.model.read { try await $0.repository(place).newCounts() }) ?? new
            show(list)
        }
        return (MenuAction.menu(submoduleActions(place).map { closing($0) }), list)
    }

    func submoduleActions(_ path: String) -> [MenuAction] {
        [
            MenuAction("Pull") { [weak self] in self?.pull(in: path) },
            MenuAction("Push\u{2026}") { [weak self] in self?.push(in: path) },
            MenuAction("Fetch") { [weak self] in
                self?.run("Could not fetch") {
                    try await $0.model.git(.fetching, in: path) { try await $0.fetch(environment: $1, stopper: $2) }
                    $0.note("Fetched")
                }
            },
            MenuAction("New Branch\u{2026}") { [weak self] in self?.askForBranch(at: "HEAD", named: path, in: path) },
            MenuAction("Open in Window") { [weak self] in if let self, let root = model.root { onOpenProject(root.appendingPathComponent(path)) } },
        ]
    }

    @objc func updateSubmodules(_ sender: Any?) {
        run("Could not update the submodules") {
            let problems = try await $0.model.git(.updatingSubmodules) { try await $0.updateSubmodules(downloads: true, environment: $1, stopper: $2) }
            if problems.isEmpty { $0.note("Submodules updated") } else { $0.report("Some submodules could not be updated", problems.joined(separator: "\n\n")) }
        }
    }

    // MARK: Branches

    @objc func newBranch(_ sender: Any?) { askForBranch(at: "HEAD", named: model.head?.title ?? "here") }

    func askForBranch(at commit: String, named start: String, in place: String? = nil) {
        askForText("New branch from \(start)", "It becomes the current branch." + (hasRunningCommand ? "\n\n\(busyText) in this folder." : ""), placeholder: "Name", button: "Create") { controller, name, _ in
            controller.run("Could not create \u{201C}\(name)\u{201D}") {
                $0.tell(try await $0.model.git(.switching, in: place) { git, environment, _ in try await git.createBranch(name, at: commit, environment: environment) }, target: name)
                $0.note("Created \(name)")
            }
        }
    }

    func askToRename(_ branch: Branch, in place: String?) {
        askForText("Rename \u{201C}\(branch.name)\u{201D}", "Only here: a branch of this name on the remote keeps it.", text: branch.name, button: "Rename") { controller, name, _ in
            guard name != branch.name else { return }
            controller.run("Could not rename \u{201C}\(branch.name)\u{201D}") {
                try await $0.model.git(.working, in: place) { git, environment, _ in try await git.rename(branch, to: name, environment: environment) }
                $0.note("Renamed")
            }
        }
    }

    func askToDelete(_ branch: Branch, in place: String?) {
        run("Could not delete \u{201C}\(branch.name)\u{201D}") { controller in
            let (commit, lost) = try await controller.model.read { git in
                let git = try await git.repository(place)
                return (try await git.commit(of: branch), try await git.commitsOnly(on: branch))
            }
            var text = branch.isRemote ? "It is deleted on the remote, for everyone." : "Only here: a branch of this name on the remote stays."
            if lost.count > 0 {
                text += "\n\n\(Self.commits(lost.count)) \(lost.count == 1 ? "is" : "are") on no other branch and will be lost:\n\n" + lost.subjects.joined(separator: "\n") + (lost.count > lost.subjects.count ? "\nand \(lost.count - lost.subjects.count) more" : "")
            }
            controller.ask("Delete \u{201C}\(branch.name)\u{201D}?", text, button: "Delete", isDestructive: true, isFinal: branch.isRemote || lost.count > 0) {
                $0.run("Could not delete \u{201C}\(branch.name)\u{201D}") {
                    try await $0.model.git(branch.isRemote ? .pushing : .working, in: place) { try await $0.delete(branch, at: commit, environment: $1, stopper: $2) }
                    $0.note("Deleted")
                }
            }
        }
    }

    /// What a branch would bring.
    func compare(_ branch: Branch, with current: String) {
        run("Could not compare") { controller in
            let (head, other) = try await controller.model.read { (try await $0.headCommit(), try await $0.commit(of: branch)) }
            guard let head, head != other else { return controller.note("No difference") }
            controller.showFiles(of: FileRevision(commit: other, parent: head), title: "\(current)  \u{2192}  \(branch.name)")
        }
    }

    // MARK: Stashes

    @objc func stashChanges(_ sender: Any?) {
        askForText("Stash all changes?", "They are put aside, and the files go back to the latest commit. Stashes brings them back.", placeholder: "Message, if you like", box: "Also new files that git does not know", button: "Stash", mayBeEmpty: true) { controller, message, withNew in
            controller.run("Could not stash") {
                let did = try await $0.model.git(.stashing) { git, environment, _ in try await git.stash(message, withNewFiles: withNew, environment: environment) }
                $0.note(did ? "Stashed" : "Nothing to stash")
            }
        }
    }

    @objc func showStashes(_ sender: Any?) {
        dropdown?.close()
        let list = FilterListView(twoLines: false, label: "Stashes")
        list.emptyText = "Loading\u{2026}"
        var found: [Stash] = []
        list.onChoose = { [weak self] row in
            self?.dropdown?.close()
            if let stash = found.first(where: { $0.commit == row.id }) { self?.showFiles(of: stash.revision, title: stash.message) }
        }
        list.onMenu = { [weak self] row in
            guard let self, let stash = found.first(where: { $0.commit == row.id }) else { return nil }
            @MainActor func action(_ title: String, _ work: @escaping (ProjectWindowController) -> Void) -> MenuAction { MenuAction(title) { [weak self] in self?.dropdown?.close(); if let self { work(self) } } }
            return MenuAction.menu([
                action("Show Changes") { $0.showFiles(of: stash.revision, title: stash.message) },
                action("Apply") { $0.apply(stash, drops: false) },
                action("Apply and Delete") { $0.apply(stash, drops: true) },
                action("Delete\u{2026}") { controller in
                    controller.ask("Delete this stash?", "\u{201C}\(stash.message)\u{201D}\n\nIts changes are lost.", button: "Delete", isFinal: true) {
                        $0.run("Could not delete the stash") {
                            try await $0.model.git(.stashing) { git, environment, _ in try await git.drop(stash, environment: environment) }
                            $0.note("Deleted")
                        }
                    }
                },
            ])
        }
        Task { [weak self, weak list] in
            do {
                found = try await self?.model.read { try await $0.stashes() } ?? []
                list?.emptyText = "No stashes"
            } catch { list?.emptyText = Self.message(error) }
            let dates = RelativeDateTimeFormatter()
            list?.rows = found.map { .init(id: $0.commit, title: $0.message, trailing: dates.localizedString(for: $0.date, relativeTo: .now), symbol: "tray") }
        }
        open(list, below: branchButton, actions: [MenuAction("Stash Changes\u{2026}") { [weak self] in self?.stashChanges(nil) }])
    }

    private func apply(_ stash: Stash, drops: Bool) {
        askWhileBusy("Apply the stash", "Applying it", button: "Apply") {
            $0.run("Could not apply the stash") {
                $0.show(try await $0.model.git(.stashing) { git, environment, _ in try await git.apply(stash, drops: drops, environment: environment) }, done: "Applied")
            }
        }
    }

    // MARK: Commits

    func take(_ commit: Commit, reverts: Bool) {
        askWhileBusy(reverts ? "Revert \(commit.shortID)" : "Cherry-pick \(commit.shortID)", "This", button: reverts ? "Revert" : "Cherry-Pick") {
            $0.run(reverts ? "Could not revert \(commit.shortID)" : "Could not cherry-pick \(commit.shortID)") {
                let result = try await $0.model.git(reverts ? .reverting : .working) { git, environment, _ in
                    reverts ? try await git.revertCommit(commit, environment: environment) : try await git.cherryPick(commit, environment: environment)
                }
                $0.show(result, done: reverts ? "Reverted" : "Cherry-picked")
            }
        }
    }

    /// `work` gets the latest commit, and whether a remote has the one that would change.
    private func withHead(_ commit: String, _ work: @escaping (ProjectWindowController, _ head: String, _ isPublished: Bool) -> Void) {
        run("Could not read the commit") { controller in
            let (head, isPublished) = try await controller.model.read { (try await $0.headCommit(), try await $0.isPublished(commit)) }
            if let head { work(controller, head, isPublished) }
        }
    }

    private static let forceNote = "\n\nIt was pushed already: the next push has to be forced, and others who have it get in trouble."

    func askToReset(to commit: Commit) {
        withHead(commit.id) { controller, head, _ in
            guard let window = controller.window, window.isVisible, head != commit.id else { return controller.note("Already there") }
            let alert = NSAlert()
            alert.messageText = "Reset \(controller.model.head?.title ?? "the branch") to \(commit.shortID)?"
            alert.informativeText = "\u{201C}\(commit.subject)\u{201D}\n\nThe commits after it leave the branch. Keep Changes leaves what they changed in your files. Go Back changes the files too, and git refuses if that would lose something you did not commit."
            for title in ["Keep Changes", "Go Back", "Cancel"] { alert.addButton(withTitle: title) }
            alert.beginSheetModal(for: window) { [weak controller] response in
                guard let controller, response != .alertThirdButtonReturn else { return }
                controller.reset(to: commit.id, response == .alertFirstButtonReturn ? .keepingChanges : .withFiles, from: head)
            }
        }
    }

    private func reset(to commit: String, _ mode: ResetMode, from head: String) {
        run("Could not reset") {
            try await $0.model.git(.working) { git, environment, _ in try await git.reset(to: commit, mode, from: head, environment: environment) }
            $0.note("Reset")
        }
    }

    @objc func undoCommit(_ sender: Any?) {
        run("Could not undo the commit") { controller in
            let latest = try await controller.model.read { try await $0.history(.branch("HEAD"), limit: 1).first }
            guard let latest, let parent = latest.parents.first else { return controller.report("There is nothing to undo", "The branch has no commit before the latest one.") }
            let isPublished = try await controller.model.read { try await $0.isPublished(latest.id) }
            controller.ask("Undo the latest commit?", "\u{201C}\(latest.subject)\u{201D}\n\nWhat it changed stays in your files, not committed." + (isPublished ? Self.forceNote : ""), button: "Undo Commit") {
                $0.reset(to: parent, .keepingChanges, from: latest.id)
            }
        }
    }

    func askToEdit(_ commit: Commit, squashes: Bool) {
        run("Could not read the message") { controller in
            let (own, before) = try await controller.model.read { git in
                (try await git.message(of: commit.id).text, squashes ? try await git.message(of: commit.parents[0]).text : "")
            }
            controller.withHead(commit.id) { controller, head, isPublished in
                controller.askForText(squashes ? "Squash \(commit.shortID) into the commit before it" : "Message of \(commit.shortID)",
                                      (squashes ? "Both become one commit with this message." : "The commits after it are built again.") + (isPublished ? Self.forceNote : ""),
                                      text: squashes ? before + "\n\n" + own : own, isLong: true, button: squashes ? "Squash" : "Change") { controller, text, _ in
                    controller.edit(commit, squashes ? .squash(text) : .reword(text), from: head, done: squashes ? "Squashed" : "Changed")
                }
            }
        }
    }

    func askToDrop(_ commit: Commit) {
        withHead(commit.id) { controller, head, isPublished in
            controller.ask("Drop \(commit.shortID)?", "\u{201C}\(commit.subject)\u{201D}\n\nThe commit and what it changed leave the branch." + (isPublished ? Self.forceNote : ""), button: "Drop", isFinal: true) {
                $0.edit(commit, .drop, from: head, done: "Dropped")
            }
        }
    }

    private func edit(_ commit: Commit, _ edit: CommitEdit, from head: String, done: String) {
        run("Could not change \(commit.shortID)") {
            $0.show(try await $0.model.git(.rebasing) { git, environment, _ in try await git.edit(commit, edit, from: head, environment: environment) }, done: done)
        }
    }

    // MARK: Tags

    func askForTag(at commit: Commit) {
        askForText("New tag at \(commit.shortID)", "\u{201C}\(commit.subject)\u{201D}", placeholder: "Name, such as v1.2.0", button: "Create") { controller, name, _ in
            controller.run("Could not create the tag") {
                try await $0.model.git(.working) { git, environment, _ in try await git.createTag(name, at: commit.id, environment: environment) }
                $0.note("Tagged")
            }
        }
    }

    func pushTag(_ name: String) {
        ask("Push the tag \u{201C}\(name)\u{201D}?", "Everyone can see it on the remote then.", button: "Push") {
            $0.run("Could not push the tag") { $0.note("Pushed to \(try await $0.model.git(.pushing) { try await $0.pushTag(name, environment: $1, stopper: $2) })") }
        }
    }

    func askToDeleteTag(_ name: String) {
        ask("Delete the tag \u{201C}\(name)\u{201D}?", "Only here: on the remote it stays.", button: "Delete", isDestructive: true) {
            $0.run("Could not delete the tag") {
                try await $0.model.git(.working) { git, environment, _ in try await git.deleteTag(name, environment: environment) }
                $0.note("Deleted")
            }
        }
    }

    // MARK: Conflicts

    /// "Yours" is what you wrote: in a rebase git puts that on top of the others, and calls it theirs.
    func askToTake(_ side: ConflictSide, _ files: [ChangedFile]) {
        let isRebase = if case .rebasing? = model.operation { true } else { false }
        let names = files.prefix(8).map(\.path).joined(separator: "\n") + (files.count > 8 ? "\nand \(files.count - 8) more" : "")
        ask("Take \(side == .ours ? "your" : "their") version?", names + "\n\nThe other version is left out. What is in the \(files.count == 1 ? "file" : "files") now goes to the Trash.", button: side == .ours ? "Take Yours" : "Take Theirs") {
            $0.run("Could not take this version") { controller in
                let trash = controller.model.moveToTrash
                try await controller.model.git(.working) { git, environment, _ in
                    try await git.resolve(files.map(\.path), taking: isRebase ? (side == .ours ? .theirs : .ours) : side, environment: environment, discard: trash)
                }
                controller.note("Resolved")
            }
        }
    }

    func markResolved(_ files: [ChangedFile]) {
        run("Could not mark as resolved") {
            try await $0.model.add(files)
            $0.note("Marked as resolved")
        }
    }

    // MARK: Asking for a text

    /// `box`: a second question that can be checked.
    func askForText(_ title: String, _ detail: String, text: String = "", placeholder: String = "", isLong: Bool = false, box: String? = nil, button: String, mayBeEmpty: Bool = false,
                    then work: @escaping (ProjectWindowController, String, Bool) -> Void) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let check = NSButton(checkboxWithTitle: box ?? "", target: nil, action: nil)
        let height: CGFloat = isLong ? 120 : 24, below: CGFloat = box == nil ? 0 : 28
        let whole = NSView(frame: NSRect(x: 0, y: 0, width: isLong ? 420 : 300, height: height + below))
        let read: () -> String, first: NSView
        if isLong {
            let scroll = NSTextView.scrollableTextView(), view = scroll.documentView as! NSTextView
            view.isRichText = false
            view.font = .systemFont(ofSize: 13)
            view.string = text
            scroll.borderType = .bezelBorder
            scroll.frame = NSRect(x: 0, y: below, width: whole.frame.width, height: height)
            whole.addSubview(scroll)
            (read, first) = ({ view.string }, view)
        } else {
            let field = NSTextField(frame: NSRect(x: 0, y: below, width: whole.frame.width, height: height))
            field.stringValue = text
            field.placeholderString = placeholder
            whole.addSubview(field)
            (read, first) = ({ field.stringValue }, field)
        }
        if box != nil {
            check.frame = NSRect(x: 0, y: 0, width: whole.frame.width, height: 20)
            check.state = .on
            whole.addSubview(check)
        }
        alert.accessoryView = whole
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = first
        alert.beginSheetModal(for: window) { [weak self] response in
            let text = read().trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, mayBeEmpty || !text.isEmpty, let self else { return }
            work(self, text, check.state == .on)
        }
    }
}
