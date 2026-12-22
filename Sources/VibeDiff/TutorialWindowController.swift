import AppKit

/// One page of the tutorial: what a part of the app is for, and its keys, which can be changed right there.
struct TutorialStep {
    struct Key {
        let title: String, action: Selector, tag: Int
        init(_ title: String, _ action: Selector, tag: Int = 0) { (self.title, self.action, self.tag) = (title, action, tag) }
    }

    let symbol: String, title: String, text: String
    let keys: [Key]
    /// What Show Me does in the window of the project.
    let shows: Selector

    private typealias Window = ProjectWindowController

    static let all: [TutorialStep] = [
        .init(symbol: "folder", title: "Projects, branches and files", text: "The names at the top left are lists: click one and type to filter. Every project opens in a window of its own.",
              keys: [.init("Switch project", #selector(Window.switchProject(_:))), .init("Branches", #selector(Window.switchBranch(_:))), .init("Go to a file by its name", #selector(Window.goToFile(_:)))],
              shows: #selector(Window.goToFile(_:))),
        .init(symbol: "plus.forwardslash.minus", title: "Read what changed", text: "Changes lists every file that is not committed. In the file, a mark stands beside each change: green is new, blue is changed, a red wedge is where lines were removed. Click one to see what was there.",
              keys: [.init("Show the changes", #selector(Window.showChanges(_:))), .init("Next change, also in the next file", #selector(Window.nextChange(_:))), .init("Previous change", #selector(Window.previousChange(_:))),
                     .init("Side by side", #selector(Window.chooseMode(_:)), tag: 1)],
              shows: #selector(Window.showChanges(_:))),
        .init(symbol: "chevron.left.forwardslash.chevron.right", title: "Find your way in the code", text: "\u{2318}-click a name to go to where it is defined. Above a function stands how many places use it: click that to see them.",
              keys: [.init("Go back", #selector(Window.goBack(_:))), .init("Select more: word, expression, block", #selector(CodeView.extendSelection(_:))), .init("Show the open file in the tree", #selector(Window.showFiles(_:)))],
              shows: #selector(Window.showFiles(_:))),
        .init(symbol: "magnifyingglass", title: "Search", text: "Find in Files searches the whole project and shows the code around each match.",
              keys: [.init("Find in files", #selector(Window.showSearchPanel(_:))), .init("Find in the open file", #selector(Window.showFindBar(_:))), .init("Next match", #selector(Window.findNextMatch(_:)))],
              shows: #selector(Window.showSearchPanel(_:))),
        .init(symbol: "text.bubble", title: "Work with Claude Code", text: "At the right is Claude Code in its own terminal window, a tab for each chat. Send it the selected code, or name the open file, to ask about it.",
              keys: [.init("Go to the chat", #selector(Window.showSidePane(_:))), .init("New chat", #selector(Window.newChat(_:))), .init("Send the selected code to Claude", #selector(Window.sendSelectionToClaude(_:))), .init("Add the open file", #selector(Window.addFileToClaude(_:))), .init("Show or hide the chat", #selector(Window.toggleSidePane(_:)))],
              shows: #selector(Window.showSidePane(_:))),
        .init(symbol: "checkmark.circle", title: "Commit, pull and push", text: "Commit gives every changed file a box. Pull also brings submodules up to date, and a push shows its commits and asks first.",
              keys: [.init("Commit", #selector(Window.openCommit(_:))), .init("Pull", #selector(Window.pull(_:))), .init("Push", #selector(Window.pushBranch(_:))), .init("New branch", #selector(Window.newBranch(_:)))],
              shows: #selector(Window.openCommit(_:))),
        .init(symbol: "arrow.triangle.branch", title: "The history", text: "The git log shows branches and commits. Right-click a commit to check it out, take it over, undo it, or change it; right-click a branch to merge, rename or delete it.",
              keys: [.init("Git log", #selector(Window.toggleGitLog(_:)))],
              shows: #selector(Window.showGitLogItem(_:))),
        .init(symbol: "arrow.triangle.pull", title: "Pull requests", text: "Those that wait for you on GitHub, GitLab or Bitbucket. Read the files, answer and resolve what was said, approve or merge, or send one to Claude.",
              keys: [.init("Pull requests", #selector(Window.showReviews(_:)))],
              shows: #selector(Window.showReviews(_:))),
        .init(symbol: "terminal", title: "Scripts and terminals", text: "A double click on a script of a package.json runs it. Its output and your terminals are tabs below the code.",
              keys: [.init("Scripts", #selector(Window.toggleScriptList(_:))), .init("Terminal", #selector(Window.toggleTerminal(_:))), .init("Run or restart the last script", #selector(Window.runScript(_:)))],
              shows: #selector(Window.showTerminal(_:))),
    ]
}

/// Goes through the app in steps. It stays beside the window, which can be used meanwhile.
final class TutorialWindowController: NSWindowController {
    private static let size = NSSize(width: 440, height: 430)
    private(set) var index = 0
    private let picture = NSImageView(), heading = NSTextField(labelWithString: ""), text = NSTextField(wrappingLabelWithString: ""), count = NSTextField(labelWithString: "")
    private let keys = NSStackView(), hint = NSTextField(wrappingLabelWithString: "")
    let backButton = NSButton(title: "Back", target: nil, action: nil), nextButton = NSButton(title: "Next", target: nil, action: nil), showButton = NSButton(title: "Show Me", target: nil, action: nil)
    /// Does something in the window of the project.
    var onShow: (Selector) -> Void = { _ in }
    var onAllShortcuts: () -> Void = {}
    static let usualHint = "Click the keys to change them. Later: VibeDiff \u{203A} Keyboard Shortcuts."

    init() {
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        window.title = "Tutorial"
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.hidesOnDeactivate = true
        window.becomesKeyOnlyIfNeeded = true
        super.init(window: window)
        picture.contentTintColor = .controlAccentColor
        picture.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        heading.lineBreakMode = .byWordWrapping
        text.font = .systemFont(ofSize: 13)
        text.isSelectable = false
        for label in [count, hint] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
        }
        hint.isSelectable = false
        keys.orientation = .vertical
        keys.alignment = .leading
        keys.spacing = 8
        for (button, action) in [(backButton, #selector(back(_:))), (nextButton, #selector(next(_:))), (showButton, #selector(show(_:)))] {
            button.target = self
            button.action = action
            button.bezelStyle = .push
        }
        nextButton.keyEquivalent = "\r"
        let content = NSView()
        for view in [picture, heading, text, keys, hint, count, showButton, backButton, nextButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let width = Self.size.width - 48
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: content.topAnchor, constant: 22), picture.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), picture.heightAnchor.constraint(equalToConstant: 34),
            heading.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 10), heading.leadingAnchor.constraint(equalTo: picture.leadingAnchor),
            text.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8), text.leadingAnchor.constraint(equalTo: picture.leadingAnchor), text.widthAnchor.constraint(equalToConstant: width),
            keys.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 18), keys.leadingAnchor.constraint(equalTo: picture.leadingAnchor), keys.widthAnchor.constraint(equalToConstant: width),
            hint.leadingAnchor.constraint(equalTo: picture.leadingAnchor), hint.widthAnchor.constraint(equalToConstant: width), hint.bottomAnchor.constraint(equalTo: nextButton.topAnchor, constant: -14),
            hint.topAnchor.constraint(greaterThanOrEqualTo: keys.bottomAnchor, constant: 10),
            count.leadingAnchor.constraint(equalTo: picture.leadingAnchor), count.centerYAnchor.constraint(equalTo: nextButton.centerYAnchor),
            nextButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24), nextButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20), nextButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            backButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -8), backButton.centerYAnchor.constraint(equalTo: nextButton.centerYAnchor),
            showButton.trailingAnchor.constraint(equalTo: backButton.leadingAnchor, constant: -8), showButton.centerYAnchor.constraint(equalTo: nextButton.centerYAnchor),
        ])
        window.contentView = content
        window.setContentSize(Self.size)
        go(to: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func go(to index: Int) {
        guard TutorialStep.all.indices.contains(index) else { return close() }
        self.index = index
        let step = TutorialStep.all[index]
        picture.image = NSImage(systemSymbolName: step.symbol, accessibilityDescription: nil)
        heading.stringValue = step.title
        text.stringValue = step.text
        hint.stringValue = Self.usualHint
        count.stringValue = "\(index + 1) of \(TutorialStep.all.count)"
        backButton.isEnabled = index > 0
        nextButton.title = index == TutorialStep.all.count - 1 ? "Done" : "Next"
        keys.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for key in step.keys {
            guard let entry = Shortcuts.shared.entry(key.action, tag: key.tag) else { continue }
            let row = ShortcutRow(entry, title: key.title) { [weak self] in self?.hint.stringValue = $0 ?? Self.usualHint }
            keys.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: keys.widthAnchor).isActive = true
        }
    }

    /// At the top right of a window, below its header.
    func open(over parent: NSWindow?) {
        guard let window else { return }
        go(to: 0)
        if let frame = parent?.frame { window.setFrameTopLeftPoint(NSPoint(x: frame.maxX - window.frame.width - 16, y: frame.maxY - 48)) } else { window.center() }
        window.orderFront(nil)
    }

    @objc private func back(_ sender: Any?) { go(to: index - 1) }
    @objc private func next(_ sender: Any?) { go(to: index + 1) }
    @objc private func show(_ sender: Any?) { onShow(TutorialStep.all[index].shows) }
}
