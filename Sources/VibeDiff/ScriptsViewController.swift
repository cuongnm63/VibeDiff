import AppKit
import VibeDiffCore

/// The scripts of every `package.json`, by package. A double click runs one, or shows the output of one that runs.
final class ScriptsViewController: SidebarListController {
    private let model: ProjectModel
    private let runner: ScriptRunner
    private var closedPackages: Set<String> = []

    init(model: ProjectModel, runner: ScriptRunner) {
        self.model = model
        self.runner = runner
        super.init(label: "npm scripts")
        titleLabel.stringValue = "npm Scripts"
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

    private static func rowID(_ script: ScriptID) -> String { script.folder + "\n" + script.name }

    private func open(_ row: TreeRow) {
        for package in model.packages {
            for script in package.scripts {
                let id = ScriptID(folder: package.folder, name: script.name)
                // Never a restart: a stray click would end a dev server.
                if Self.rowID(id) == row.id { return runner.isActive(id) ? runner.show(id) : runner.run(id) }
            }
        }
    }

    override func update() {
        guard isViewLoaded else { return }
        emptyLabel.isHidden = !model.packages.isEmpty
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
        list.show(rows)
    }
}
