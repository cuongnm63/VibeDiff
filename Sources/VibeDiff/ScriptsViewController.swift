import AppKit
import VibeDiffCore

/// The scripts of every `package.json`, by package, and the shell scripts below them. A double click runs one, or shows the output of one that runs.
final class ScriptsViewController: SidebarListController {
    private let model: ProjectModel
    private let runner: ScriptRunner
    private var closedPackages: Set<String> = []

    init(model: ProjectModel, runner: ScriptRunner) {
        self.model = model
        self.runner = runner
        super.init(label: "Scripts")
        titleLabel.stringValue = "Scripts"
        emptyLabel.stringValue = "No scripts"
        list.opensOnDoubleClick = true
        list.onOpen = { [weak self] row in self?.open(row) }
        list.onToggle = { [weak self] id in
            guard let self else { return }
            if closedPackages.remove(id) == nil { closedPackages.insert(id) }
            update()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static let filesID = "\n"
    private static func rowID(_ script: ScriptID) -> String { script.isFile ? filesID + script.name : script.folder + "\n" + script.name }
    private var scripts: [ScriptID] { model.packages.flatMap { package in package.scripts.map { ScriptID(folder: package.folder, name: $0.name) } } + model.shellScripts.map(ScriptID.init(file:)) }

    private func open(_ row: TreeRow) {
        guard let id = scripts.first(where: { Self.rowID($0) == row.id }) else { return }
        // Never a restart: a stray click would end a dev server.
        if runner.isActive(id) { runner.show(id) } else { runner.run(id) }
    }

    override func update() {
        guard isViewLoaded else { return }
        emptyLabel.isHidden = model.hasScripts
        var rows: [TreeRow] = []
        for package in model.packages {
            let isOpen = !closedPackages.contains(package.folder)
            rows.append(TreeRow(id: package.folder, name: package.name, kind: .folder(isOpen: isOpen), symbol: "shippingbox",
                                trailing: package.manager.rawValue, toolTip: package.folder.isEmpty ? "package.json" : package.folder + "/package.json"))
            guard isOpen else { continue }
            for script in package.scripts {
                let id = ScriptID(folder: package.folder, name: script.name)
                rows.append(TreeRow(id: Self.rowID(id), name: script.name, depth: 1, toolTip: script.command, isMarked: runner.isActive(id), hasDot: true))
            }
        }
        if !model.shellScripts.isEmpty {
            let isOpen = !closedPackages.contains(Self.filesID)
            rows.append(TreeRow(id: Self.filesID, name: "Shell Scripts", kind: .folder(isOpen: isOpen), symbol: "terminal"))
            if isOpen {
                rows += model.shellScripts.map { path in
                    let id = ScriptID(file: path)
                    return TreeRow(id: Self.rowID(id), name: path, depth: 1, toolTip: path, isMarked: runner.isActive(id), hasDot: true)
                }
            }
        }
        list.show(rows)
    }
}
