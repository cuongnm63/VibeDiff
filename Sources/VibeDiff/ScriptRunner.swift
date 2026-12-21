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
    /// Of closed tabs; a new run of the same script waits for them.
    private var endings: [ScriptID: ProcessTeardown] = [:]
    var onChange: () -> Void = {}
    /// Its output should come into view.
    var onShow: (ScriptRun) -> Void = { _ in }

    init(model: ProjectModel, store: ProjectStore) {
        self.model = model
        self.store = store
        chosen = store.chosenScript
    }

    // MARK: Node.js

    /// For the project's top folder; a package below may ask for another one in a file of its own.
    private(set) var node = NodeUse.shell { didSet { if node != oldValue { onNode() } } }
    private(set) var installations: NodeInstallations?
    private(set) var nodeRequest: (file: String, text: String)?
    var onNode: () -> Void = {}
    private var nodeReading: Task<Void, Never>?

    private var branch: String? { if case .branch(let name)? = model.head { name } else { nil } }
    var nodeChoice: NodeChoice { store.node.choice(on: branch, hasFile: nodeRequest != nil) }

    /// After every look at the disk: another branch can ask for another version.
    func refreshNode() {
        guard !model.packages.isEmpty, nodeReading == nil else { return }
        nodeReading = Task { [weak self] in
            await self?.readNode()
            self?.nodeReading = nil
        }
    }

    func readNode() async {
        let found = NodeInstallations(environment: await environment())
        guard let root = model.root else { return }
        installations = found
        nodeRequest = NodeInstallations.request(in: "", root: root)
        node = found.use(store.node, on: branch, in: "", root: root)
    }

    func choose(_ choice: NodeChoice) {
        store.node.choose(choice, on: branch)
        Task { await readNode() }
    }

    func chooseNodeForAllBranches() {
        store.node.chooseForAll(nodeChoice)
        Task { await readNode() }
    }

    // MARK: Scripts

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

    /// Runs a script, or runs it again; a running one is ended first. Without `shows` only its tab says so.
    func run(_ script: ScriptID, shows: Bool = true) {
        choose(script)
        if !script.isInstall { store.scriptHistory = [script] + history.filter { $0 != script } }
        let run: ScriptRun
        if let known = self.run(of: script) {
            run = known
            run.restart()
        } else {
            run = ScriptRun(script: script) { [weak self] in
                await self?.plan(script) ?? .failure(.init(reason: "The window was closed."))
            }
            run.onChange = { [weak self] in self?.onChange() }
            run.onRun = { [weak self] in self?.run(script) }
            runs.append(run)
            run.launch()
        }
        onChange()
        if shows { onShow(run) }
    }

    /// Waits for the list of packages, which is not there yet right after a window opens, and for an earlier run that still ends.
    private func plan(_ script: ScriptID) async -> Result<ScriptRun.Plan, ScriptRun.Failure> {
        let environment = await environment()
        let deadline = ContinuousClock.now + .seconds(15)
        while !model.hasReadPackages || endings[script]?.isAlive == true, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if endings[script]?.isAlive == false { endings[script] = nil }
        if script.isFile { return file(script.name, environment) }
        if script.isInstall {
            guard let root = model.root else { return .failure(.init(reason: "The project is not open.")) }
            let folder = script.folder.isEmpty ? root : root.appendingPathComponent(script.folder, isDirectory: true)
            let manager = PackageManager.used(in: script.folder, root: root)
            return withNode(environment, in: script.folder, root) { .init(program: manager.rawValue, arguments: ["install"], folder: folder, environment: $0, node: $1) }
        }
        guard let root = model.root, let package = model.packages.first(where: { $0.folder == script.folder }) else {
            return .failure(.init(reason: "There is no package.json with scripts in \(script.folder.isEmpty ? "this project" : script.folder) now."))
        }
        let folder = script.folder.isEmpty ? root : root.appendingPathComponent(script.folder, isDirectory: true)
        return withNode(environment, in: script.folder, root) { .init(program: package.manager.rawValue, arguments: ["run", script.name], folder: folder, environment: $0, node: $1) }
    }

    /// In the top folder, where one would type its path. Node.js as for the other scripts: many call npm.
    private func file(_ path: String, _ environment: [String: String]) -> Result<ScriptRun.Plan, ScriptRun.Failure> {
        guard let root = model.root, let command = ShellScript.command(of: root.appendingPathComponent(path)) else { return .failure(.init(reason: "There is no \(path) now.")) }
        let plan = { ScriptRun.Plan(program: command[0], arguments: Array(command.dropFirst()), folder: root, environment: $0, node: $1) }
        return model.packages.isEmpty ? .success(plan(environment, nil)) : withNode(environment, in: (path as NSString).deletingLastPathComponent, root, plan)
    }

    private func withNode(_ environment: [String: String], in folder: String, _ root: URL, _ plan: ([String: String], String?) -> ScriptRun.Plan) -> Result<ScriptRun.Plan, ScriptRun.Failure> {
        switch NodeInstallations(environment: environment).use(store.node, on: branch, in: folder, root: root) {
        case .shell: .success(plan(environment, nil))
        case .version(let version, _): .success(plan(version.applied(to: environment), version.name))
        case .missing(let name, let file):
            .failure(.init(reason: "Node.js \(name)\(file.map { ", which \($0) asks for," } ?? "") is not installed. Install it, or choose another one next to Run."))
        }
    }

    func show(_ script: ScriptID) {
        guard let run = run(of: script) else { return }
        choose(script)
        onShow(run)
    }

    /// What Run in the header will run, which is never an install; nothing starts.
    func choose(_ script: ScriptID) {
        guard chosen != script, !script.isInstall else { return }
        chosen = script
        store.chosenScript = script
        onChange()
    }

    func stop(_ script: ScriptID) { run(of: script)?.stop() }

    /// Ends the script and forgets its output.
    func close(_ run: ScriptRun) {
        guard let index = runs.firstIndex(where: { $0 === run }) else { return }
        runs.remove(at: index)
        // One that was still waiting for an earlier run leaves nothing itself.
        if let ending = run.ending { endings[run.script] = ending }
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
