import AppKit
import VibeDiffCore

/// Something to choose in a menu or a dropdown.
final class MenuAction: NSObject {
    let title: String
    let isEnabled: Bool
    private let run: () -> Void

    init(_ title: String, isEnabled: Bool = true, run: @escaping () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.run = run
    }

    @objc func choose(_ sender: Any?) { run() }

    static let separator = MenuAction("-") {}

    static func menu(_ actions: [MenuAction]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            if action === separator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: action.title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = action
            // The target alone is not kept.
            item.representedObject = action
            item.isEnabled = action.isEnabled
            menu.addItem(item)
        }
        return menu
    }
}

extension GitActivity {
    var title: String {
        switch self {
        case .switching: "Switching\u{2026}"
        case .merging: "Merging\u{2026}"
        case .rebasing: "Rebasing\u{2026}"
        case .continuing: "Continuing\u{2026}"
        case .aborting: "Aborting\u{2026}"
        case .fetching: "Fetching\u{2026}"
        case .checking: "Checking\u{2026}"
        case .pushing: "Pushing\u{2026}"
        case .committing: "Committing\u{2026}"
        case .adding: "Adding\u{2026}"
        case .reverting: "Reverting\u{2026}"
        }
    }
}

extension GitOperation {
    var title: String { self == .merging ? "Merging" : "Rebasing" }
    var noun: String { self == .merging ? "Merge" : "Rebase" }
}

// MARK: The branch button

extension ProjectWindowController {
    func showBranch() {
        let head = model.head
        if let title = model.activity?.title ?? gitNote ?? model.operation?.title ?? head?.title { branchButton.show(title) }
        branchButton.isEnabled = model.activity?.canStop ?? true
        branchButton.toolTip = switch (model.operation, head) {
        case (.merging?, _): "A merge into \(head?.title ?? "the branch") waits for you"
        case (.rebasing(let branch)?, _): "The rebase of \(branch ?? "this branch") waits for you"
        case (nil, .branch(let name)?): name
        case (nil, .detached(let commit)?): "No branch, at commit \(commit)"
        case (nil, nil): nil
        }
        let item = window?.toolbar?.items.first { $0.view === branchButton }
        if item?.isHidden != (head == nil) { item?.isHidden = head == nil }
    }

    /// Shown on the branch button for a moment, in place of the branch.
    func note(_ text: String) {
        gitNoteTask?.cancel()
        gitNote = text
        showBranch()
        NSAccessibility.post(element: branchButton, notification: .announcementRequested, userInfo: [.announcement: text])
        gitNoteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            gitNote = nil
            showBranch()
        }
    }

    /// For the whole repository; the same above the branches and in the button's context menu.
    func gitActions() -> [MenuAction] {
        if let operation = model.operation {
            return [
                MenuAction("Continue \(operation.noun)") { [weak self] in self?.continueGitOperation(nil) },
                MenuAction("Abort \(operation.noun)\u{2026}") { [weak self] in self?.abortGitOperation(nil) },
            ]
        }
        var items = [MenuAction("Commit\u{2026}") { [weak self] in self?.openCommit(nil) }, MenuAction("Fetch") { [weak self] in self?.fetchRemotes(nil) }]
        if case .branch(let name)? = model.head {
            items.append(MenuAction("Push \(name)\u{2026}") { [weak self] in self?.pushBranch(nil) })
        }
        return items
    }

    /// What the button's context menu shows; while a fetch or push runs, so does a click.
    func branchMenu() -> NSMenu? {
        guard model.head != nil else { return nil }
        if let activity = model.activity {
            guard activity.canStop else { return nil }
            let title = switch activity {
            case .fetching: "Stop Fetching"
            case .pushing: "Stop Pushing"
            case .committing: "Stop Committing"
            default: "Stop"
            }
            return MenuAction.menu([MenuAction(title) { [weak self] in self?.model.stopActivity() }])
        }
        return MenuAction.menu(gitActions())
    }

    func showBranchMenu() {
        dropdown?.close()
        if let menu = branchMenu() { popUpMenu(menu, NSPoint(x: 0, y: branchButton.bounds.maxY + 4), branchButton) }
    }

    @objc func switchBranch(_ sender: Any?) {
        guard model.activity == nil else { return showBranchMenu() }
        guard let head = model.head, !closesOpenDropdown(of: branchButton) else { return }
        let list = FilterListView(twoLines: false, label: "Branches")
        list.emptyText = "Loading\u{2026}"
        var branches: [Branch] = [], dates: [String: String] = [:]
        func branch(_ row: FilterListView.Row) -> Branch? { branches.first { $0.reference == row.id } }
        list.onChoose = { [weak self, weak list] row in
            let chosen = branch(row)
            if chosen?.hasLocal == true { list?.openSelectedMenu(); return }
            self?.dropdown?.close()
            if !row.isCurrent, let chosen { self?.askAndSwitch(to: chosen) }
        }
        list.onMenu = { [weak self] row in branch(row).flatMap { self?.menu(for: $0, isCurrent: row.isCurrent) } }
        /// `Local` and `Remote`, each with its folders. One is closed, unless the current branch is in it or it is a remote.
        let showTree = { [weak self, weak list] in
            guard let self, let list else { return }
            var rows: [FilterListView.Row] = []
            func isCurrent(_ branch: Branch) -> Bool { !branch.isRemote && head == .branch(branch.name) }
            func add(_ folder: BranchFolder, id: String, depth: Int, opensAll: Bool) {
                for inner in folder.folders {
                    let own = id + inner.path, isOpen = self.openBranchFolders[own] ?? (opensAll || inner.contains(where: isCurrent))
                    rows.append(.init(id: own, title: inner.name, toolTip: inner.path, trailing: "\(inner.count)", depth: depth, isOpen: isOpen, symbol: "folder"))
                    if isOpen { add(inner, id: id, depth: depth + 1, opensAll: false) }
                }
                for entry in folder.entries {
                    rows.append(.init(id: entry.branch.reference, title: entry.name, toolTip: entry.branch.name, trailing: dates[entry.branch.reference] ?? "", isCurrent: isCurrent(entry.branch),
                                      depth: depth, symbol: "arrow.triangle.branch"))
                }
            }
            for (title, isRemote) in [("Local", false), ("Remote", true)] {
                let tree = BranchFolder(of: branches.filter { $0.isRemote == isRemote }), isOpen = openBranchFolders[title] ?? true
                guard tree.count > 0 else { continue }
                rows.append(.init(id: title, title: title, trailing: "\(tree.count)", isOpen: isOpen))
                if isOpen { add(tree, id: title + "/", depth: 1, opensAll: isRemote) }
            }
            list.tree = rows
        }
        list.onToggle = { [weak self] row in
            self?.openBranchFolders[row.id] = row.isOpen == false
            showTree()
        }
        Task { [weak self, weak list] in
            do {
                branches = try await self?.model.branches() ?? []
                list?.emptyText = "No branches yet"
            } catch {
                list?.emptyText = Self.message(error)
            }
            let formatter = RelativeDateTimeFormatter()
            for branch in branches { dates[branch.reference] = formatter.localizedString(for: branch.date, relativeTo: .now) }
            // Typing looks through all of them, also those in closed folders; the latest come first then.
            list?.rows = branches.map { branch in
                .init(id: branch.reference, title: branch.name, trailing: dates[branch.reference] ?? "", isCurrent: !branch.isRemote && head == .branch(branch.name), symbol: "arrow.triangle.branch")
            }
            showTree()
        }
        open(list, below: branchButton, actions: gitActions())
    }

    func menu(for branch: Branch, isCurrent: Bool) -> NSMenu? {
        if isCurrent { return MenuAction.menu(gitActions().map { item in closing(item) }) }
        let isFree = model.operation == nil
        var items: [MenuAction] = []
        if !branch.hasLocal { items.append(MenuAction("Switch to \(branch.name)", isEnabled: isFree) { [weak self] in self?.askAndSwitch(to: branch) }) }
        if case .branch(let current)? = model.head {
            items.append(MenuAction("Merge \(branch.name) into \(current)", isEnabled: isFree) { [weak self] in self?.askAndMerge(branch, into: current) })
            items.append(MenuAction("Rebase \(current) onto \(branch.name)", isEnabled: isFree) { [weak self] in self?.askAndRebase(current, onto: branch) })
        }
        return MenuAction.menu(items.map { item in closing(item) })
    }

    /// The same item, which closes the dropdown first.
    private func closing(_ item: MenuAction) -> MenuAction {
        MenuAction(item.title, isEnabled: item.isEnabled) { [weak self] in
            self?.dropdown?.close()
            item.choose(nil)
        }
    }
}

// MARK: Actions

extension ProjectWindowController {
    /// The changes with a box at each file, and the message below them.
    @objc func openCommit(_ sender: Any?) {
        dropdown?.close()
        for floating in [finder, searchPanel] as [FloatingPanel] { floating.close(restoringFocus: false) }
        if model.baseline == .uncommitted, model.hasList, model.files.isEmpty { return note("Nothing to commit") }
        setBaseline(.uncommitted)
        showSidebar(.changes)
        changes.openCommit()
    }

    func commit(_ files: [ChangedFile], _ message: String, pushes: Bool) {
        run("Could not commit") {
            try await $0.model.commit(files, message: message)
            $0.changes.committed(message)
            $0.note("Committed")
            if pushes { $0.pushBranch(nil) }
        }
    }

    @objc func fetchRemotes(_ sender: Any?) {
        run("Could not fetch") {
            try await $0.model.fetch()
            $0.note("Fetched")
        }
    }

    @objc func pushBranch(_ sender: Any?) {
        run("Could not push") { controller in
            guard let plan = try await controller.model.pushPlan() else { return }
            let target = "\(plan.remote)/\(plan.branch)"
            switch plan.kind {
            case .nothing: controller.note("Nothing to push")
            case .behind:
                controller.report("Nothing to push", "\(target) has \(Self.commits(plan.behind)) that \(plan.branch) does not have. Merge \(target) or rebase onto it to get them.")
            case .protected:
                controller.report("\(target) has other commits",
                                  "It has \(Self.commits(plan.behind)) that \(plan.branch) does not have. Merge \(target) or rebase onto it first, then push.\n\nVibeDiff never force pushes to this branch.")
            case .create, .push, .force: controller.askAndPush(plan, to: target)
            }
        }
    }

    private func askAndPush(_ plan: PushPlan, to target: String) {
        let list = { (commits: [String], count: Int) in
            commits.joined(separator: "\n") + (count > commits.count ? "\nand \(count - commits.count) more" : "")
        }
        var text: String
        switch plan.kind {
        case .create:
            text = "\(plan.branch) is not on \(plan.remote) yet and will be created there"
                + (plan.ahead == 0 ? "." : " with \(Self.commits(plan.ahead)):\n\n\(list(plan.commits, plan.ahead))")
        case .force:
            text = "The history of \(plan.branch) was changed. On \(plan.remote), \(Self.commits(plan.behind)) will be replaced by \(plan.ahead) of yours."
                + (plan.lostCount == 0 ? " No change gets lost."
                    : "\n\nLost on \(plan.remote), because these are not in your branch:\n\n\(list(plan.lost, plan.lostCount))")
                + "\n\nIf someone pushes in the meantime, nothing is replaced."
        default: text = "\(Self.commits(plan.ahead)) to \(target):\n\n\(list(plan.commits, plan.ahead))"
        }
        let isForced = plan.kind == .force
        ask("\(isForced ? "Force push" : "Push") \u{201C}\(plan.branch)\u{201D} to \(plan.remote)?", text,
            button: isForced ? "Force Push" : "Push", isFinal: isForced) { controller in
            controller.run("Could not push") {
                try await $0.model.push(plan)
                $0.note("Pushed")
            }
        }
    }

    private func askAndSwitch(to branch: Branch) {
        askWhileBusy("Switch to \u{201C}\(branch.name)\u{201D}", "Switching", button: "Switch") { $0.switchNow(to: branch) }
    }

    private func switchNow(to branch: Branch) {
        run("Could not switch to \u{201C}\(branch.name)\u{201D}") { controller in
            controller.tell(try await controller.model.switchTo(branch), target: branch.name)
        }
    }

    func tell(_ notice: SwitchNotice?, target: String) {
        switch notice {
        case .hookFailed(let detail):
            report("Switched to \u{201C}\(target)\u{201D}, but a git hook failed", detail)
        case .leftCommits(let count, let commit):
            report("\(Self.commits(count)) \(count == 1 ? "is" : "are") on no branch now",
                   "You were at commit \(commit) without a branch. To keep it, run this in the terminal:\n\ngit branch new-name \(commit)")
        case nil: break
        }
    }

    private func askAndMerge(_ branch: Branch, into current: String) {
        askWhileBusy("Merge \u{201C}\(branch.name)\u{201D} into \u{201C}\(current)\u{201D}", "Merging", button: "Merge") {
            $0.run("Could not merge \u{201C}\(branch.name)\u{201D}") { $0.show(try await $0.model.merge(branch, into: current), done: "Merged") }
        }
    }

    private func askAndRebase(_ current: String, onto branch: Branch) {
        askWhileBusy("Rebase \u{201C}\(current)\u{201D} onto \u{201C}\(branch.name)\u{201D}", "Rebasing", button: "Rebase") {
            $0.run("Could not rebase onto \u{201C}\(branch.name)\u{201D}") { $0.show(try await $0.model.rebase(current, onto: branch), done: "Rebased") }
        }
    }

    @objc func continueGitOperation(_ sender: Any?) {
        guard let operation = model.operation else { return }
        let id = model.operationID
        askWhileBusy("Continue the \(operation.noun.lowercased())", "Going on", button: "Continue") {
            $0.run("Could not continue the \(operation.noun.lowercased())") {
                $0.show(try await $0.model.continueOperation(id), done: operation == .merging ? "Merged" : "Rebased")
            }
        }
    }

    @objc func abortGitOperation(_ sender: Any?) {
        guard let operation = model.operation else { return }
        let noun = operation.noun.lowercased(), id = model.operationID
        ask("Abort the \(noun)?", "The branch goes back to where it was before. What was resolved or changed since then is lost."
            + (hasRunningCommand ? "\n\n\(busyText) in this folder." : ""), button: "Abort \(operation.noun)", isFinal: true) {
            $0.run("Could not abort the \(noun)") {
                try await $0.model.abortOperation(id)
                $0.note("Aborted")
            }
        }
    }

    private func show(_ result: GitResult, done: String) {
        switch result {
        case .done: note(done)
        case .upToDate: note("Up to date")
        case .stopped(conflicts: 0):
            report("Git resolved the conflicts as you did before", "Look at the changes. Then click \u{201C}\(model.operation?.title ?? "Merging")\u{201D} at the top of the window and choose Continue, or Abort to go back.")
        case .stopped(let count):
            showSidebar(.changes)
            report("\(count) \(count == 1 ? "file is" : "files are") in conflict",
                   "Marked ! in Changes. Resolve \(count == 1 ? "it" : "them") with Claude or in the terminal. Then click \u{201C}\(model.operation?.title ?? "Merging")\u{201D} at the top of the window and choose Continue, or Abort to go back.")
        }
    }

    // MARK: Questions

    private static func commits(_ count: Int) -> String { "\(count) \(count == 1 ? "commit" : "commits")" }
    static func message(_ error: Error) -> String { (error as? GitError)?.message ?? error.localizedDescription }
    var busyText: String { isChatBusy ? "Claude is still working" : "A command is still running in the terminal" }

    func run(_ failure: String, _ work: @escaping (ProjectWindowController) async throws -> Void) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await work(self)
            } catch is CancellationError {
                note("Stopped")
            } catch {
                report(failure, Self.message(error))
            }
        }
    }

    private func askWhileBusy(_ title: String, _ verb: String, button: String, then work: @escaping (ProjectWindowController) -> Void) {
        guard hasRunningCommand else { return work(self) }
        ask("\(title) now?", "\(busyText) in this folder. \(verb) changes the files under it.", button: button, then: work)
    }

    /// Return says yes, unless `isFinal`: what is lost then cannot be brought back.
    func ask(_ title: String, _ text: String, button: String, isDestructive: Bool = false, isFinal: Bool = false,
                     then work: @escaping (ProjectWindowController) -> Void) {
        // Behind another question it waits for its turn.
        guard let window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        let confirm = alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        confirm.hasDestructiveAction = isDestructive || isFinal
        if isFinal { confirm.keyEquivalent = "" }
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn, let self { work(self) }
        }
        // An alert takes Return away from a red button while it opens, so it is given back afterwards.
        if !isFinal { alert.window.defaultButtonCell = confirm.cell as? NSButtonCell }
    }

    func report(_ title: String, _ detail: String) {
        guard let window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = title
        // A thousand lines would push the button off the screen. Git begins with the reason, a hook often ends with it.
        let lines = detail.split(separator: "\n", omittingEmptySubsequences: false)
        alert.informativeText = lines.count <= 16 ? detail : (lines.prefix(6) + ["\u{2026}"] + lines.suffix(9)).joined(separator: "\n")
        alert.beginSheetModal(for: window)
    }
}
