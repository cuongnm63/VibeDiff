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
    let bar = TabBar(addTitle: "Go to File (\u{21E7}\u{2318}N)", label: "Files")
    var onAdd: () -> Void = {}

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
        bar.onClose = { [weak self] id in if let self, let tab = tab(id) { close(tab) } }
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

    /// Called after every update of the model, before the code is shown.
    func update() {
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
        if tabs.isEmpty { model.selection = nil } else { show(tabs[min(index, tabs.count - 1)]) }
        code.forgetPlace(of: tab.id)
        showTabs()
    }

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

    private func showTabs() {
        guard isViewLoaded else { return }
        let names = Dictionary(grouping: tabs.filter { $0.past == nil }) { ($0.path as NSString).lastPathComponent }
        let paths = Set(tabs.map(\.path))
        let changed = Dictionary(model.files.lazy.filter { paths.contains($0.path) }.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        bar.show(tabs.map { tab in
            let path = tab.path as NSString, name = path.lastPathComponent, folder = path.deletingLastPathComponent as NSString
            // Files of the same name say where they are.
            let title = names[name, default: []].count > 1 && folder.length > 0 ? "\(folder.lastPathComponent)/\(name)" : name
            if let past = tab.past?.revision {
                return .init(id: ObjectIdentifier(tab), title: "\(name) @ \(past.shortCommit)", toolTip: "\(tab.path) in commit \(past.shortCommit)", isPassing: tab.isPassing)
            }
            return .init(id: ObjectIdentifier(tab), title: title, toolTip: tab.path, isPassing: tab.isPassing,
                         mark: changed[tab.path].flatMap { FileMark($0) })
        }, shown: shown.map { ObjectIdentifier($0) })
    }
}
