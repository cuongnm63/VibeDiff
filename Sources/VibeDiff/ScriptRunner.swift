import Foundation
import VibeDiffCore

/// The scripts of one window: what runs, the one the header shows, and the ones used before.
final class ScriptRunner {
    private let model: ProjectModel
    private let store: ProjectStore
    /// In the order of their tabs.
    private(set) var runs: [ScriptRun] = []
    private(set) var chosen: ScriptID?
    var environment: () async -> [String: String] = { await LoginEnvironmentCache.environment() }
    var onChange: () -> Void = {}
    /// Its output should come into view.
    var onShow: (ScriptRun) -> Void = { _ in }

    init(model: ProjectModel, store: ProjectStore) {
        self.model = model
        self.store = store
        chosen = store.chosenScript
    }

    var history: [ScriptID] { store.scriptHistory }
    var runningCount: Int { runs.count(where: \.isActive) }
    var isRunning: Bool { runningCount > 0 }
    func run(of script: ScriptID) -> ScriptRun? { runs.first { $0.script == script } }
    func isActive(_ script: ScriptID) -> Bool { run(of: script)?.isActive == true }

    /// With the package's name when the script is not the top one's.
    func title(_ script: ScriptID) -> String {
        guard !script.folder.isEmpty else { return script.name }
        let package = model.packages.first { $0.folder == script.folder }?.name ?? (script.folder as NSString).lastPathComponent
        return "\(script.name) \u{00B7} \(package)"
    }

    /// Runs a script, or runs it again; a running one is ended first.
    func run(_ script: ScriptID) {
        choose(script)
        store.scriptHistory = [script] + history.filter { $0 != script }
        let run: ScriptRun
        if let known = self.run(of: script) {
            run = known
            run.restart()
        } else {
            let root = model.root ?? model.folder
            run = ScriptRun(script: script, manager: model.packages.first { $0.folder == script.folder }?.manager ?? .npm, root: root,
                            environment: { [weak self] in await self?.environment() ?? [:] })
            run.onChange = { [weak self] in self?.onChange() }
            runs.append(run)
            run.launch()
        }
        onChange()
        onShow(run)
    }

    func show(_ script: ScriptID) {
        guard let run = run(of: script) else { return }
        choose(script)
        onShow(run)
    }

    /// What Run in the header will run; nothing starts.
    func choose(_ script: ScriptID) {
        guard chosen != script else { return }
        chosen = script
        store.chosenScript = script
        onChange()
    }

    func stop(_ script: ScriptID) { run(of: script)?.stop() }

    /// Ends the script and forgets its output.
    func close(_ run: ScriptRun) {
        guard let index = runs.firstIndex(where: { $0 === run }) else { return }
        runs.remove(at: index)
        ProcessTeardown.finishLater([run.shutdown()].compactMap { $0 })
        onChange()
    }

    func forget(_ script: ScriptID) {
        store.scriptHistory = history.filter { $0 != script }
        if chosen == script, run(of: script) == nil {
            chosen = history.first
            store.chosenScript = chosen
        }
        onChange()
    }

    func shutdown() -> [ProcessTeardown] {
        onChange = {}
        onShow = { _ in }
        defer { runs = [] }
        return runs.compactMap { $0.shutdown() }
    }
}
