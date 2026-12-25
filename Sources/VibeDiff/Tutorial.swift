import AppKit
import VibeDiffCore

/// One place in the window: what it is for, and its keys, which can be changed right there.
@MainActor struct TutorialStep {
    struct Key {
        let title: String, action: Selector, tag: Int
        init(_ title: String, _ action: Selector, tag: Int = 0) { (self.title, self.action, self.tag) = (title, action, tag) }
    }

    typealias Window = ProjectWindowController

    let title: String, text: String
    var keys: [Key] = []
    /// Whether this project has it now.
    var isThere: @MainActor (Window) -> Bool = { _ in true }
    /// Brings it on screen.
    var prepare: @MainActor (Window) async -> Void = { _ in }
    /// Where it is on the screen; nil while it cannot be seen.
    let area: @MainActor (Window) -> NSRect?

    static let all: [TutorialStep] = [
        .init(title: "Your project", text: "Click the name for your other projects. Each opens in a window of its own.",
              keys: [.init("Projects", #selector(Window.switchProject(_:)))], area: { area(of: $0.projectButton) }),
        .init(title: "The branch", text: "The branch you are on. An arrow beside it means there are new commits to pull. Click it to switch, pull, push, or start a new one.",
              keys: [.init("Branches", #selector(Window.switchBranch(_:))), .init("Pull", #selector(Window.pull(_:)))], area: { area(of: $0.branchButton) }),
        .init(title: "All files", text: "This icon shows every file of the project. You can also open one by its name, or search the text of all of them.",
              keys: [.init("Go to a file", #selector(Window.goToFile(_:))), .init("Find in files", #selector(Window.showSearchPanel(_:)))], area: { area(of: $0.strip.buttons[.files]) }),
        .init(title: "What changed", text: "Every file that is not committed yet. This list follows Claude while it works. Click a file to read it.",
              keys: [.init("Show the changes", #selector(Window.showChanges(_:)))], prepare: { $0.showSidebar(.changes) }, area: { area(of: $0.sidebar.lists) }),
        .init(title: "A change in the file", text: "Green is new, blue is changed, and a red wedge is where lines were removed. Click the mark to see what was there before, or check Show changes above the file to have them all open.",
              keys: [.init("Next change", #selector(Window.nextChange(_:))), .init("Previous change", #selector(Window.previousChange(_:)))],
              isThere: hasChange, prepare: showChange, area: { $0.code.codeView.shownMark }),
        .init(title: "All changes of the file", text: "The same marks for the whole file, from top to bottom. Click one to go there.",
              isThere: hasChange, prepare: showChange, area: { $0.code.codeView.changeMarks.isEmpty ? nil : area(of: $0.code.ruler) }),
        .init(title: "Before and after", text: "These show old and new in one column, or side by side. A second click goes back to the whole file.",
              keys: [.init("One column", #selector(Window.chooseMode(_:)), tag: 0), .init("Side by side", #selector(Window.chooseMode(_:)), tag: 1)], area: { area(of: $0.modeControl) }),
        .init(title: "Follow the code", text: "\u{2318}-click a name to go to where it is defined. Above a function stands how many places use it: click that to see them.",
              keys: [.init("Go back", #selector(Window.goBack(_:)))], isThere: { $0.model.loaded != nil }, area: { area(of: $0.fileTabs.view) }),
        .init(title: "Claude Code", text: "Claude Code in its own terminal window, a tab for each chat. Send it the code you selected, or the open file, and ask about it.",
              keys: [.init("Send the selected code", #selector(Window.sendSelectionToClaude(_:))), .init("Send it, or the open file without a selection", #selector(Window.addFileToClaude(_:))), .init("New chat", #selector(Window.newChat(_:)))],
              prepare: showChat, area: { area(of: $0.rightPane.view) }),
        .init(title: "The Claude account", text: "Which account this project uses. Click it to add another one, for work and for yourself, and choose one for each project.",
              prepare: showChat, area: { area(of: $0.rightPane.accountButton) }),
        .init(title: "Commit", text: "Check the files, write the message, and commit. A push shows its commits and asks first.",
              keys: [.init("Commit", #selector(Window.openCommit(_:))), .init("Push", #selector(Window.pushBranch(_:)))],
              isThere: { !$0.model.files.isEmpty }, prepare: { $0.openCommit(nil) }, area: { $0.changes.isCommitting ? area(of: $0.changes.commitView) : nil }),
        .init(title: "Pull requests", text: "Those that wait for your review on GitHub, GitLab or Bitbucket. Read the files, answer comments, approve, merge, or send one to Claude.",
              keys: [.init("Pull requests", #selector(Window.showReviews(_:)))], area: { area(of: $0.strip.buttons[.reviews]) }),
        .init(title: "Issues", text: "Your issues in Linear, with an API key of yours. Start a branch for one, send it to Claude, change its state or comment on it.",
              keys: [.init("Issues", #selector(Window.showIssues(_:)))], isThere: { $0.showsIssues }, area: { area(of: $0.strip.buttons[.issues]) }),
        .init(title: "Scripts", text: "The scripts of every package.json. A double click runs one; its output is a tab below the code.",
              keys: [.init("Scripts", #selector(Window.toggleScriptList(_:))), .init("Run the last one again", #selector(Window.runScript(_:)))],
              isThere: { $0.model.hasScripts }, area: { area(of: $0.strip.scriptsButton) }),
        .init(title: "Git log", text: "Branches and commits. Right-click a commit to check it out, take it over, undo it or change it.",
              keys: [.init("Git log", #selector(Window.toggleGitLog(_:)))], area: { area(of: $0.strip.gitButton) }),
        .init(title: "Terminal", text: "Your own shell in the project folder, below the code. Open as many as you want.",
              keys: [.init("Terminal", #selector(Window.toggleTerminal(_:)))], area: { area(of: $0.strip.terminalButton) }),
        .init(title: "Project settings", text: "What belongs to this project only. Turn on Linear here to have your issues beside the code, and choose which projects of Linear they come from.",
              area: { area(of: $0.settingsButton) }),
        .init(title: "That was all", text: "Click here to see this again. All shortcuts are in VibeDiff \u{203A} Keyboard Shortcuts.", area: { area(of: $0.helpButton) }),
    ]

    static func area(of view: NSView?) -> NSRect? {
        guard let view, let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        // What a view shows can reach over its edges.
        let shown = view.visibleRect.intersection(view.bounds)
        guard shown.width > 1, shown.height > 1 else { return nil }
        return window.convertToScreen(view.convert(shown, to: nil))
    }

    private static func changedFile(_ window: Window) -> ChangedFile? { window.model.files.first { $0.status != .deleted } }
    private static func hasChange(_ window: Window) -> Bool { changedFile(window) != nil }

    private static func showChange(_ window: Window) async {
        let view = window.code.codeView
        if window.modeControl.selected != .full { window.modeControl.onChoose(.full) }
        if view.changeMarks.isEmpty { window.model.selection = changedFile(window) }
        for _ in 0..<30 where view.changeMarks.isEmpty && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        if !Task.isCancelled, let first = view.changeMarks.first, view.shownMark == nil { window.code.goToChange(first.index, centers: true) }
    }

    private static func showChat(_ window: Window) {
        guard window.split.sideItem.isCollapsed else { return }
        window.split.sideItem.isCollapsed = false
        window.rightPane.startShown()
    }
}

extension CodeView {
    /// On the screen, the first mark that can be seen.
    fileprivate var shownMark: NSRect? {
        guard let window, !isHiddenOrHasHiddenAncestor, let area = changeMarks.lazy.map({ self.area(of: $0).intersection(self.visibleRect) }).first(where: { !$0.isEmpty }) else { return nil }
        return window.convertToScreen(convert(area, to: nil))
    }
}

/// Goes through the window place by place: everything but the place is dimmed, and a bubble beside it says what it is. The window can be used meanwhile.
@MainActor final class Tutorial {
    private(set) var index = 0
    let bubble = TutorialBubble()
    private let shade = TutorialShade()
    private weak var project: ProjectWindowController?
    private var task: Task<Void, Never>?, timer: Timer?, observer: NSObjectProtocol?
    private(set) var area: NSRect?
    private(set) var isOpen = false
    var onClose: () -> Void = {}

    /// What the steps open is closed again at the end.
    private struct Before { let content: SidebarViewController.Content, hidesList: Bool, hidesChat: Bool, isCommitting: Bool, mode: DiffMode }
    private var before: Before?

    init(_ project: ProjectWindowController) {
        self.project = project
        bubble.onNext = { [weak self] in self?.step(1) }
        bubble.onBack = { [weak self] in self?.step(-1) }
        bubble.onSkip = { [weak self] in self?.close() }
    }

    func start() {
        guard !isOpen, let project, let window = project.window else { return }
        isOpen = true
        before = Before(content: project.sidebar.shown, hidesList: project.split.changesItem.isCollapsed, hidesChat: project.split.sideItem.isCollapsed,
                        isCommitting: project.changes.isCommitting, mode: project.modeControl.selected)
        for panel in [shade, bubble] as [NSWindow] { panel.appearance = window.appearance }
        window.addChildWindow(shade, ordered: .above)
        window.addChildWindow(bubble, ordered: .above)
        bubble.alphaValue = 0
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        // Panes move without a word: by hand, or because the window became another size.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        go(to: 0, 1)
    }

    private func step(_ direction: Int) { go(to: index + direction, direction) }

    /// The next one in this direction that the window has.
    private func go(to wanted: Int, _ direction: Int) {
        guard let project else { return close() }
        let steps = TutorialStep.all
        var next = wanted
        while steps.indices.contains(next), !steps[next].isThere(project) { next += direction }
        guard steps.indices.contains(next) else { return direction > 0 ? close() : () }
        task?.cancel()
        task = Task { [weak self] in
            project.showProject()
            project.dropdown?.close()
            if self?.before?.isCommitting == false { project.changes.closeCommit() }
            await steps[next].prepare(project)
            project.window?.contentView?.layoutSubtreeIfNeeded()
            for _ in 0..<20 where steps[next].area(project) == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
            guard let self, isOpen, !Task.isCancelled else { return }
            guard steps[next].area(project) != nil else { return go(to: next + direction, direction) }
            show(next)
        }
    }

    private func show(_ next: Int) {
        guard let project else { return }
        index = next
        area = nil
        let there = TutorialStep.all.indices.filter { $0 == next || TutorialStep.all[$0].isThere(project) }
        bubble.show(TutorialStep.all[next], (there.firstIndex(of: next) ?? 0) + 1, of: there.count)
        follow()
        bubble.alphaValue = 1
        bubble.makeKeyAndOrderFront(nil)
    }

    private func follow() {
        guard isOpen, let window = project?.window, let project else { return }
        // It stays where it was while its place cannot be seen.
        let now = TutorialStep.all[index].area(project) ?? area
        guard let now, now != area || shade.frame != window.frame else { return }
        area = now
        shade.point(at: now, in: window)
        let room = window.frame.insetBy(dx: 12, dy: 12), screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? room
        bubble.setFrameOrigin(Self.place(bubble.frame.size, beside: now, in: room.intersects(screen) ? room.intersection(screen) : room))
    }

    /// Below or above what is wide, beside what is high, and in a corner of what leaves no room.
    static func place(_ size: NSSize, beside area: NSRect, in room: NSRect) -> NSPoint {
        let gap: CGFloat = 14
        let x = max(room.minX, min(area.minX, room.maxX - size.width)), y = max(room.minY, min(area.maxY - size.height, room.maxY - size.height))
        let below = NSPoint(x: x, y: area.minY - gap - size.height), above = NSPoint(x: x, y: area.maxY + gap)
        let right = NSPoint(x: area.maxX + gap, y: y), left = NSPoint(x: area.minX - gap - size.width, y: y)
        let all = area.width > area.height ? [below, above, right, left] : [right, left, below, above]
        return all.first { room.insetBy(dx: -1, dy: -1).contains(NSRect(origin: $0, size: size)) }
            ?? NSPoint(x: max(room.minX, min(area.maxX - size.width - 24, room.maxX - size.width)), y: max(room.minY, area.minY + 24))
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        task?.cancel()
        timer?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        let hadKeyboard = bubble.isKeyWindow
        for panel in [bubble, shade] as [NSWindow] {
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
        restore()
        if hadKeyboard { project?.window?.makeKey() }
        onClose()
    }

    private func restore() {
        guard let project, let before, project.window?.isVisible == true else { return }
        if !before.isCommitting { project.changes.closeCommit() }
        if project.modeControl.selected != before.mode { project.modeControl.onChoose(before.mode) }
        // The person may be reading a pull request by now.
        if project.isInProject { project.split.sideItem.isCollapsed = before.hidesChat }
        if project.isInProject, project.sidebar.shown != before.content { project.sidebar.show(before.content) }
        project.split.changesItem.isCollapsed = before.hidesList
        project.showSidebar()
    }
}

/// Dims the window but for one place. Clicks go through it.
final class TutorialShade: NSWindow {
    private let dim = CAShapeLayer(), ring = CAShapeLayer()
    private var hole: NSRect?

    init() {
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        // Layers with a path need no bitmap of the window's size.
        let view = NSView()
        view.layer = CALayer()
        view.wantsLayer = true
        contentView = view
        dim.fillRule = .evenOdd
        ring.fillColor = nil
        ring.lineWidth = 2.5
        for layer in [dim, ring] { view.layer?.addSublayer(layer) }
    }

    override var canBecomeKey: Bool { false }
    // Like the window below it, also partly off the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// `area` is on the screen.
    func point(at area: NSRect, in window: NSWindow) {
        let resized = frame.size != window.frame.size
        if frame != window.frame { setFrame(window.frame, display: true) }
        let whole = NSRect(origin: .zero, size: frame.size), space: CGFloat = min(area.width, area.height) < 120 ? 4 : 1
        let hole = area.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: -space, dy: -space).intersection(whole.insetBy(dx: 2, dy: 2))
        guard !hole.isEmpty else { return }
        let isDark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // As round as the window; too round is not seen, too little shows outside of it.
        let corner: CGFloat = window.styleMask.contains(.fullScreen) ? 0 : ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 26, minorVersion: 0, patchVersion: 0)) ? 20 : 10
        let radius = min(8, hole.width / 2, hole.height / 2), outline = CGPath(roundedRect: hole, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let path = CGMutablePath()
        path.addPath(CGPath(roundedRect: whole, cornerWidth: corner, cornerHeight: corner, transform: nil))
        path.addPath(outline)
        let moves = self.hole != nil && !resized && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (layer, path) in [(dim, path as CGPath), (ring, outline)] {
            if moves {
                let move = CABasicAnimation(keyPath: "path")
                move.fromValue = layer.presentation()?.path ?? layer.path
                move.duration = 0.25
                move.timingFunction = .init(name: .easeInEaseOut)
                layer.add(move, forKey: "path")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.frame = whole
            layer.path = path
            CATransaction.commit()
        }
        dim.fillColor = NSColor.black.withAlphaComponent(isDark ? 0.5 : 0.32).cgColor
        window.effectiveAppearance.performAsCurrentDrawingAppearance { ring.strokeColor = Theme.commentMark.cgColor }
        self.hole = hole
    }
}

/// What is said about one place.
final class TutorialBubble: NSPanel {
    private static let width: CGFloat = 340, inset: CGFloat = 16
    static let usualHint = "Click the keys to change them."
    private let heading = NSTextField(labelWithString: ""), text = NSTextField(wrappingLabelWithString: ""), hint = NSTextField(wrappingLabelWithString: ""), count = NSTextField(labelWithString: "")
    private let keys = NSStackView(), all = NSStackView()
    let skipButton = NSButton(title: "Skip", target: nil, action: nil), backButton = NSButton(title: "Back", target: nil, action: nil), nextButton = NSButton(title: "Next", target: nil, action: nil)
    var onNext: () -> Void = {}, onBack: () -> Void = {}, onSkip: () -> Void = {}

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        text.font = .systemFont(ofSize: 13)
        for label in [hint, count] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
        }
        for label in [text, hint] {
            label.isSelectable = false
            label.preferredMaxLayoutWidth = Self.width - 2 * Self.inset
        }
        for (button, action) in [(skipButton, #selector(skip(_:))), (backButton, #selector(back(_:))), (nextButton, #selector(next(_:)))] {
            button.target = self
            button.action = action
            button.bezelStyle = .push
        }
        nextButton.keyEquivalent = "\r"
        keys.orientation = .vertical
        keys.alignment = .leading
        keys.spacing = 6
        let space = NSView()
        space.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let buttons = NSStackView(views: [count, space, skipButton, backButton, nextButton])
        buttons.spacing = 8
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        for view in [heading, text, keys, hint, buttons] as [NSView] {
            all.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        }
        all.setCustomSpacing(6, after: heading)
        all.setCustomSpacing(6, after: keys)
        all.setCustomSpacing(14, after: hint)
        all.translatesAutoresizingMaskIntoConstraints = false
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderColor = Theme.separator
        box.fillColor = Theme.background
        box.contentViewMargins = .zero
        contentView = box
        let content = box.contentView!
        content.addSubview(all)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: content.topAnchor, constant: 14), all.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            all.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.inset), all.widthAnchor.constraint(equalToConstant: Self.width - 2 * Self.inset),
        ])
    }

    override var canBecomeKey: Bool { true }

    func show(_ step: TutorialStep, _ number: Int, of total: Int) {
        heading.stringValue = step.title
        text.stringValue = step.text
        count.stringValue = "\(number) of \(total)"
        backButton.isHidden = number == 1
        skipButton.isHidden = number == total
        nextButton.title = number == total ? "Done" : "Next"
        keys.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for key in step.keys {
            guard let entry = Shortcuts.shared.entry(key.action, tag: key.tag) else { continue }
            let row = ShortcutRow(entry, title: key.title) { [weak self] message in
                self?.hint.stringValue = message ?? Self.usualHint
                self?.fit()
            }
            keys.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: keys.widthAnchor).isActive = true
        }
        keys.isHidden = step.keys.isEmpty
        hint.isHidden = step.keys.isEmpty
        hint.stringValue = Self.usualHint
        fit()
        setAccessibilityLabel("Tutorial: \(step.title)")
    }

    /// The top stays where it is.
    private func fit() {
        let height = ceil(all.fittingSize.height) + 28
        setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: Self.width, height: height), display: true)
        invalidateShadow()
    }

    @objc private func next(_ sender: Any?) { onNext() }
    @objc private func back(_ sender: Any?) { if !backButton.isHidden { onBack() } }
    @objc private func skip(_ sender: Any?) { onSkip() }
    override func cancelOperation(_ sender: Any?) { onSkip() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onSkip()
        case 123: back(nil)
        case 124: onNext()
        default: super.keyDown(with: event)
        }
    }
}
