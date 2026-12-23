import AppKit
import VibeDiffCore

/// The tabs of the files above the code. It follows the model's selection, which stays the one truth; a tab holds no content.
final class FileTabsViewController: NSViewController {
    final class Tab {
        var path: String
        /// Set for a version of the past.
        var past: ChangedFile?
        var id: String { past?.id ?? path }
        /// Passed by with the keyboard: the next file takes its place.
        var isPassing = true
        var lastShown = 0
        init(_ file: ChangedFile) {
            path = file.path
            take(file)
        }

        func take(_ file: ChangedFile) {
            path = file.path
            past = file.revision == nil ? nil : file
        }
    }

    static let limit = 30
    private let model: ProjectModel
    private let code: CodeViewController
    private(set) var tabs: [Tab] = []
    private(set) var shown: Tab?
    private var showCount = 0
    let modes = ModeControl(returnsToFile: true)
    private(set) lazy var bar = TabBar(addTitle: "Go to File or Folder", label: "Files", isOfFiles: true, trailing: modes)
    var onAdd: () -> Void = {}
    /// A file was asked for, also the one that is shown.
    var onChoose: () -> Void = {}
    private var isFollowing = false
    /// The files in the tabs changed, or the one that is shown.
    var onFiles: (OpenFiles) -> Void = { _ in }
    /// nil until `open` was called: the tabs of before are still to come.
    private var saved: OpenFiles?

    init(model: ProjectModel, code: CodeViewController) {
        self.model = model
        self.code = code
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        bar.onAdd = { [weak self] in self?.onAdd() }
        bar.onChoose = { [weak self] id in
            guard let self, let tab = tab(id) else { return }
            show(tab)
            code.focus()
        }
        bar.onKeep = { [weak self] id in if let self, let tab = tab(id), tab === shown { model.keepSelection() } }
        bar.onClose = { [weak self] id in
            if let self, let tab = tab(id) { close(tab) }
        }
        bar.onCloseOthers = { [weak self] id in
            guard let self, let tab = tab(id) else { return }
            show(tab)
            for other in tabs where other !== tab { close(other) }
        }
        code.onTyped = { [weak self] in self?.update() }
        model.onChoose = { [weak self] in if let self, !isFollowing { onChoose() } }
        addChild(code)
        for view in [bar, code.view] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            code.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
            code.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            code.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            code.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        showTabs()
    }

    private func tab(_ id: ObjectIdentifier) -> Tab? { tabs.first { ObjectIdentifier($0) == id } }

    // MARK: Files

    /// Called after every update of the model, before the code is shown.
    func update() {
        isFollowing = true
        defer { isFollowing = false }
        followRenames()
        guard let file = model.selection else {
            // Its change is gone, and it was not kept.
            guard let gone = shown else { return }
            shown = nil
            remove(gone)
            if let last = tabs.max(by: { $0.lastShown < $1.lastShown }) { show(last) }
            return showTabs()
        }
        if shown?.id != file.id { follow(file) }
        guard let shown else { return }
        if model.keepsSelection, shown.isPassing {
            shown.isPassing = false
            limitTabs()
        } else if !shown.isPassing, !model.keepsSelection {
            // Calls this again.
            return model.keepSelection()
        }
        showTabs()
    }

    /// Opens these tabs again, before those that are there already.
    func open(_ files: OpenFiles) {
        // Nobody asked for them now.
        isFollowing = true
        defer { isFollowing = false }
        saved = files
        let kept = tabs.filter { !$0.isPassing }, paths = files.paths.filter { path in !kept.contains { $0.id == path } }
        guard !paths.isEmpty else { return save() }
        let old = paths.map { path in
            let tab = Tab(ChangedFile(path: path, status: .unchanged))
            tab.isPassing = false
            return tab
        }
        tabs = old + kept
        if kept.isEmpty {
            shown = nil
            show(old.first { $0.path == files.shown } ?? old[0])
        } else {
            showTabs()
        }
    }

    private func save() {
        guard let saved else { return }
        let now = tabs.filter { $0.past == nil && !$0.isPassing }, shownPath = now.contains { $0 === shown } ? shown?.path : nil
        let files = OpenFiles(paths: now.map(\.path), shown: shownPath)
        guard files != saved else { return }
        self.saved = files
        onFiles(files)
    }

    /// A file, or a folder with files in tabs, has another place now.
    func move(_ old: String, to new: String) {
        for tab in tabs where tab.past == nil && (tab.path + "/").hasPrefix(old + "/") {
            code.forgetPlace(of: tab.id)
            tab.path = new + tab.path.dropFirst(old.count)
            if tab === shown { model.open(path: tab.path) }
        }
        showTabs()
    }

    private func followRenames() {
        let paths = Set(tabs.map(\.path))
        for file in model.files where file.oldPath.map(paths.contains) == true {
            guard let tab = tabs.first(where: { $0.id == file.oldPath }), !model.files.contains(where: { $0.path == tab.path }) else { continue }
            if let other = tabs.first(where: { $0.id == file.path }) {
                if shown === tab { shown = other }
                other.isPassing = other.isPassing && tab.isPassing
                remove(tab)
            } else {
                code.forgetPlace(of: tab.id)
                tab.path = file.path
            }
        }
    }

    private func follow(_ file: ChangedFile) {
        let next: Tab
        if let known = tabs.first(where: { $0.id == file.id }) {
            next = known
        } else if let passing = tabs.first(where: \.isPassing) {
            code.forgetPlace(of: passing.id)
            passing.take(file)
            next = passing
        } else {
            next = Tab(file)
            tabs.append(next)
        }
        shown = next
        showCount += 1
        next.lastShown = showCount
    }

    private func limitTabs() {
        while tabs.count > Self.limit, let oldest = tabs.filter({ $0 !== shown }).min(by: { $0.lastShown < $1.lastShown }) { remove(oldest) }
    }

    private func remove(_ tab: Tab) {
        tabs.removeAll { $0 === tab }
        code.forgetPlace(of: tab.id)
    }

    private func show(_ tab: Tab) {
        guard tab !== shown else { return }
        if let file = tab.past ?? model.files.first(where: { $0.path == tab.path }) { model.selection = file } else { model.open(path: tab.path) }
        // The model says nothing about a file that it already shows.
        if shown !== tab { update() }
    }

    /// The neighbour takes the place of the shown one.
    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        guard tab === shown else {
            remove(tab)
            return showTabs()
        }
        tabs.remove(at: index)
        shown = nil
        if tabs.isEmpty {
            model.selection = nil
        } else {
            show(tabs[min(index, tabs.count - 1)])
        }
        code.forgetPlace(of: tab.id)
        showTabs()
    }

    /// The one that was shown last comes first.
    var recent: [Tab] { tabs.sorted { $0.lastShown > $1.lastShown } }

    func choose(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        show(tab)
        code.focus()
    }

    func close(_ id: String) { if let tab = tabs.first(where: { $0.id == id }) { close(tab) } }

    /// False when there is none.
    func closeShown() -> Bool {
        guard let shown else { return false }
        close(shown)
        return true
    }

    func step(_ offset: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === shown }) else { return }
        show(tabs[(index + offset + tabs.count) % tabs.count])
    }

    /// Before git was asked.
    private var isTyped: Bool {
        guard model.isEdited, case .diff(let diff)? = model.loaded else { return false }
        return !diff.hunks.isEmpty
    }

    private func showTabs() {
        guard isViewLoaded else { return }
        save()
        let names = Dictionary(grouping: tabs.filter { $0.past == nil }) { ($0.path as NSString).lastPathComponent }
        let paths = Set(tabs.map(\.path))
        let changed = Dictionary(model.allChanges.lazy.filter { paths.contains($0.path) }.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        bar.show(tabs.map { tab in
            let path = tab.path as NSString, name = path.lastPathComponent, folder = path.deletingLastPathComponent as NSString
            // Files of the same name say where they are.
            let title = names[name, default: []].count > 1 && folder.length > 0 ? "\(folder.lastPathComponent)/\(name)" : name
            if let past = tab.past?.revision {
                return .init(id: ObjectIdentifier(tab), title: "\(name) \(past.label)", toolTip: "\(tab.path) in \(past.pullRequest.map { "\($0.service.request) \($0.label) of \($0.repository)" } ?? "commit \(past.shortCommit)")", isPassing: tab.isPassing, isWhole: true, icon: FileIcons.image(of: tab.path))
            }
            return .init(id: ObjectIdentifier(tab), title: title, toolTip: tab.path, isPassing: tab.isPassing, isWhole: true,
                         mark: changed[tab.path].flatMap { FileMark($0) } ?? (tab === shown && isTyped ? .modified : nil), icon: FileIcons.image(of: tab.path))
        }, shown: shown.map { ObjectIdentifier($0) })
    }
}
