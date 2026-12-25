import AppKit
import VibeDiffCore

/// What belongs to one project only: whether it shows Linear, and the issues of which projects there. Every choice counts at once.
final class ProjectSettingsSheet: NSViewController, NSTextFieldDelegate {
    private(set) var linear: LinearSettings
    private let name: String
    /// What Send to Claude begins with unless the user says otherwise.
    private let usualCommand: String?
    private let isConnected: Bool
    private let load: () async throws -> [LinearProject]
    var onLinear: (LinearSettings) -> Void = { _ in }
    var onConnect: () -> Void = {}
    var onDone: () -> Void = {}

    let linearSwitch = NSSwitch()
    let projectsField = SelectField("square.stack.3d.up", label: "Projects of Linear")
    let commandField = NSTextField()
    let connectButton = PillButton("Connect Linear\u{2026}")
    let doneButton = PillButton("Done")
    private let note = NSTextField(wrappingLabelWithString: "")
    private var projectsBox = NSStackView()
    private var connectBox = NSStackView()
    private var commandBox = NSStackView()
    private(set) var dropdown: DropdownPanel?
    /// nil until Linear has answered.
    private(set) var projects: [LinearProject]?
    private var problem: String?
    private var task: Task<Void, Never>?

    init(name: String, linear: LinearSettings, usualCommand: String?, isConnected: Bool, load: @escaping () async throws -> [LinearProject]) {
        (self.name, self.linear, self.usualCommand, self.isConnected, self.load) = (name, linear, usualCommand, isConnected, load)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let heading = NSTextField(labelWithString: "Settings of \(name)")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let title = NSTextField(labelWithString: "Show Linear")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        linearSwitch.controlSize = .small
        linearSwitch.setAccessibilityLabel("Show Linear")
        for (button, action) in [(linearSwitch, #selector(switched(_:))), (connectButton, #selector(connect(_:))), (doneButton, #selector(done(_:)))] as [(NSControl, Selector)] {
            button.target = self
            button.action = action
        }
        let about = Self.note("Your issues at the left, and the one a branch or a pull request is for. Other projects have their own switch.")
        projectsField.onOpen = { [weak self] in self?.openProjects(typing: $0) }
        projectsField.setContentHuggingPriority(NSLayoutConstraint.Priority(2), for: .horizontal)
        projectsField.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        projectsBox = Self.column([Self.label("Issues of these projects in Linear"), projectsField, note], spacing: 5)
        commandField.placeholderString = "No command"
        commandField.stringValue = linear.command ?? usualCommand ?? ""
        commandField.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        commandField.bezelStyle = .roundedBezel
        commandField.controlSize = .large
        commandField.setAccessibilityLabel("Command for Send to Claude")
        commandField.delegate = self
        commandBox = Self.column([Self.label("Send to Claude begins with"), commandField, Self.note("A skill or command of Claude Code. It gets the number and the title of the issue. Without one, Claude gets the description too.")], spacing: 5)
        let connectRow = NSStackView(views: [connectButton, NSView()])
        connectBox = Self.column([Self.note("Linear is not connected yet. One API key is enough for all projects."), connectRow], spacing: 8)

        doneButton.fill = Theme.claudeButton
        doneButton.keyEquivalent = "\r"
        let top = Self.column([NSStackView(views: [title, NSView(), linearSwitch]), about], spacing: 4), buttons = NSStackView(views: [NSView(), doneButton])
        let all = Self.column([heading, top, projectsBox, commandBox, connectBox, buttons], spacing: 16), root = NSBox()
        root.boxType = .custom
        root.borderWidth = 0
        root.fillColor = Theme.background
        root.contentViewMargins = .zero
        all.translatesAutoresizingMaskIntoConstraints = false
        root.contentView!.addSubview(all)
        NSLayoutConstraint.activate([
            all.widthAnchor.constraint(equalToConstant: 420),
            all.topAnchor.constraint(equalTo: root.contentView!.topAnchor, constant: 20),
            all.leadingAnchor.constraint(equalTo: root.contentView!.leadingAnchor, constant: 20),
            all.trailingAnchor.constraint(equalTo: root.contentView!.trailingAnchor, constant: -20),
            all.bottomAnchor.constraint(equalTo: root.contentView!.bottomAnchor, constant: -18),
        ])
        view = root
        showLinear()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // A button without the system's border does not become it by its key alone.
        view.window?.defaultButtonCell = doneButton.cell as? NSButtonCell
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Each as wide as the column.
    private static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    // MARK: Linear

    private func showLinear() {
        linearSwitch.state = linear.isShown ? .on : .off
        projectsBox.isHidden = !linear.isShown || !isConnected
        commandBox.isHidden = projectsBox.isHidden
        connectBox.isHidden = !linear.isShown || isConnected
        projectsField.show(linear.names ?? "All projects")
        note.stringValue = problem ?? ""
        note.isHidden = problem == nil
        if !projectsBox.isHidden, projects == nil, task == nil { read() }
        fit()
    }

    private func read() {
        task = Task { [weak self, load] in
            let found: Result<[LinearProject], Error>
            do { found = .success(try await load()) } catch { found = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            switch found {
            case .success(let new): (projects, problem) = (new, nil)
            case .failure(let error): problem = "The projects could not be read. " + ((error as? LinearProblem)?.text ?? error.localizedDescription)
            }
            task = nil
            if let list = dropdown?.list {
                list.emptyText = ""
                list.rows = rows
            }
            if problem == nil { showLinear() } else { (note.stringValue, note.isHidden) = (problem!, false); fit() }
        }
    }

    /// Those chosen before are there also when they are finished by now.
    private var choices: [LinearProject] {
        let read = projects ?? [], known = Set(read.map(\.id))
        return (read + linear.projects.filter { !known.contains($0.id) }).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static let all = "all"
    private var rows: [FilterListView.Row] {
        let chosen = linear.ids
        return [.init(id: Self.all, title: "All projects", trailing: "Also issues without one", isCurrent: chosen.isEmpty)]
            + choices.map { .init(id: "project " + $0.id, title: $0.name, isCurrent: chosen.contains($0.id), symbol: "square.stack.3d.up") }
            + (projects == nil && problem == nil ? [.init(id: "loading", title: "Loading\u{2026}", isMissing: true)] : [])
    }

    /// It stays open for more than one. `typing`: what was typed on the field already filters the list.
    func openProjects(typing text: String = "") {
        guard let window = view.window, !(dropdown?.button === projectsField && dropdown?.wasClosedByCurrentEvent == true) else { return }
        if projects == nil, task == nil {
            problem = nil
            showLinear()
        }
        let list = FilterListView(twoLines: false, label: "Projects of Linear")
        list.hint = "Type to find a project"
        list.rows = rows
        let panel = DropdownPanel(list: list, width: projectsField.bounds.width)
        list.onChoose = { [weak self, weak panel] row in
            guard let self else { return }
            if row.id == Self.all {
                panel?.close()
                choose([])
            } else if let project = choices.first(where: { "project " + $0.id == row.id }) { toggle(project) }
        }
        panel.onClose = { [weak self] in
            self?.projectsField.isOpen = false
            self?.dropdown = nil
        }
        dropdown = panel
        projectsField.isOpen = true
        panel.open(below: projectsField, of: window)
        if !text.isEmpty { list.insertText(text) }
    }

    func toggle(_ project: LinearProject) {
        choose(linear.ids.contains(project.id) ? linear.projects.filter { $0.id != project.id } : linear.projects + [project])
    }

    private func choose(_ projects: [LinearProject]) {
        linear.projects = projects
        dropdown?.list.rows = rows
        change()
    }

    private func change() {
        showLinear()
        onLinear(linear)
    }

    /// The window grows with its content by itself, but does not get smaller again.
    private func fit() {
        guard isViewLoaded, let window = view.window else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        if size.height < view.bounds.height { window.setContentSize(size) }
    }

    @objc private func switched(_ sender: Any?) {
        linear.isShown = linearSwitch.state == .on
        change()
    }

    func controlTextDidChange(_ notification: Notification) {
        let typed = commandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        linear.command = typed == usualCommand ?? "" ? nil : typed
        onLinear(linear)
    }

    @objc private func connect(_ sender: Any?) { onConnect() }

    @objc private func done(_ sender: Any?) {
        task?.cancel()
        dropdown?.close()
        onDone()
    }
}

// MARK: Its window

extension ProjectWindowController {
    var showsIssues: Bool { project.linear.isShown }

    @objc func showProjectSettings(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return NSSound.beep() }
        let content = ProjectSettingsSheet(name: model.repositoryName, linear: project.linear, usualCommand: knownIssueCommand, isConnected: linear.isConnected) { [linear] in try await linear.projects() }
        let sheet = NSWindow(contentViewController: content)
        sheet.styleMask = [.titled]
        sheet.appearance = window.appearance
        content.onLinear = { [weak self] in self?.setLinear($0) }
        content.onDone = { [weak self, weak sheet] in if let sheet { self?.window?.endSheet(sheet) } }
        content.onConnect = { [weak self, weak content] in
            content?.onDone()
            self?.askForLinearKey { $0.showProjectSettings(nil) }
        }
        window.beginSheet(sheet)
    }

    func setLinear(_ settings: LinearSettings) {
        project.linear = settings
        showLinearSettings()
    }

    /// Without Linear nothing of it is left in the window, and nothing is asked.
    func showLinearSettings() {
        strip.showIssues(showsIssues)
        sidebar.issues.projects = project.linear.projects
        if !showsIssues, isOnIssues { showProject() }
        showBranchIssue()
        reviewScreen.review?.updateIssue()
    }
}
