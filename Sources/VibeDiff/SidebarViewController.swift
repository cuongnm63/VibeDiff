import AppKit
import VibeDiffCore

/// The left pane: one of three lists, chosen with the icons of `IconStrip`.
final class SidebarViewController: NSViewController {
    enum Content: String, CaseIterable {
        case files, changes, scripts

        var title: String {
            switch self {
            case .files: "Files"
            case .changes: "Changes"
            case .scripts: "npm Scripts"
            }
        }

        var symbol: String {
            switch self {
            case .files: "folder"
            case .changes: "plus.forwardslash.minus"
            case .scripts: "shippingbox"
            }
        }
    }

    let changes: ChangesViewController
    let files: FilesViewController
    let scripts: ScriptsViewController
    private let model: ProjectModel
    private let store: WindowLayoutStore
    private(set) var content: Content
    /// Whether the pane is open: the list of all files is read only while it can be seen.
    var isOpen = true { didSet { if isOpen != oldValue { readFiles() } } }

    init(model: ProjectModel, runner: ScriptRunner, store: WindowLayoutStore, project: ProjectStore) {
        self.model = model
        self.store = store
        changes = ChangesViewController(model: model)
        files = FilesViewController(model: model, store: project)
        scripts = ScriptsViewController(model: model, runner: runner)
        content = store.sidebar
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = NSView()
        place()
    }

    private func controller(_ content: Content) -> SidebarListController {
        switch content {
        case .files: files
        case .changes: changes
        case .scripts: scripts
        }
    }

    /// Without scripts the changes stand in for them; the choice is kept, as the scripts may only not be read yet.
    var shown: Content { content == .scripts && model.packages.isEmpty ? .changes : content }

    func show(_ content: Content) {
        self.content = content
        store.sidebar = content
        place()
    }

    func update() {
        place()
        controller(shown).update()
    }

    func focus() { controller(shown).focus() }

    private func place() {
        guard isViewLoaded else { return }
        readFiles()
        let wanted = controller(shown)
        guard wanted.parent == nil || wanted.view.isHidden else { return }
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true
        if wanted.parent == nil {
            addChild(wanted)
            let child = wanted.view
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: view.topAnchor),
                child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        wanted.view.isHidden = false
        wanted.update()
        if hadFocus { wanted.focus() }
        for other in children where other !== wanted { other.view.isHidden = true }
    }

    private func readFiles() {
        let wanted = isOpen && shown == .files
        guard model.showsAllFiles != wanted else { return }
        model.showsAllFiles = wanted
        if !wanted { files.update() }
    }
}

/// The icons at the left edge of the window.
final class IconStrip: NSView {
    static let width: CGFloat = 40
    private(set) var buttons: [SidebarViewController.Content: NSButton] = [:]
    var onChoose: (SidebarViewController.Content) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, content) in SidebarViewController.Content.allCases.enumerated() {
            let button = StripButton(image: NSImage(systemSymbolName: content.symbol, accessibilityDescription: content.title)!,
                                     target: self, action: #selector(clicked(_:)))
            button.tag = index
            button.toolTip = content.title
            button.setAccessibilityLabel(content.title)
            buttons[content] = button
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `shown` is nil while the pane is hidden.
    func show(_ shown: SidebarViewController.Content?, hasScripts: Bool) {
        for (content, button) in buttons {
            button.state = content == shown ? .on : .off
            if content == .scripts, button.isHidden == hasScripts { button.isHidden = !hasScripts }
        }
    }

    @objc private func clicked(_ sender: NSButton) { onChoose(SidebarViewController.Content.allCases[sender.tag]) }

    override func draw(_ dirtyRect: NSRect) {
        Theme.separator.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

private final class StripButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.momentaryChange)
        isBordered = false
        imagePosition = .imageOnly
        refusesFirstResponder = true
        symbolConfiguration = .init(pointSize: 15, weight: .regular)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 30), heightAnchor.constraint(equalToConstant: 30)])
    }

    convenience init(image: NSImage, target: AnyObject, action: Selector) {
        self.init(frame: .zero)
        self.image = image
        self.target = target
        self.action = action
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var state: NSControl.StateValue {
        didSet { contentTintColor = state == .on ? .labelColor : .secondaryLabelColor }
    }

    override func draw(_ dirtyRect: NSRect) {
        if state == .on {
            Theme.inactiveSelection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}
