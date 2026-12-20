import AppKit
import VibeDiffCore

// MARK: Which Node.js the scripts run with

extension ProjectWindowController {
    func setUpNode() {
        nodeButton.target = self
        nodeButton.action = #selector(chooseNode(_:))
        runner.onNode = { [weak self] in self?.showNode() }
        showNode()
    }

    private func showNode() {
        let (title, toolTip): (String, String) = switch runner.node {
        case .shell: ("Node", "Scripts run with the Node.js of your shell")
        case .version(let version, let file): ("Node \(version.name.dropFirst())", "Scripts run with Node.js \(version.name) from \(version.source)" + (file.map { ", as \($0) asks for" } ?? ""))
        case .missing(let name, let file): ("Node \(name) missing", "Node.js \(name)\(file.map { ", which \($0) asks for," } ?? "") is not installed")
        }
        nodeButton.show(title)
        nodeButton.toolTip = toolTip + "\nClick to choose another one"
    }

    @objc func chooseNode(_ sender: Any?) {
        guard !closesOpenDropdown(of: nodeButton) else { return }
        let list = FilterListView(twoLines: false, label: "Node.js versions")
        list.emptyText = "No Node.js of nvm, fnm, Volta, asdf or mise was found"
        let show = { [weak self, weak list] in
            guard let self, let list else { return }
            let chosen = runner.nodeChoice
            var rows: [FilterListView.Row] = []
            if let request = runner.nodeRequest {
                let found = runner.installations?.version(request.text)
                rows.append(.init(id: NodeChoice.file.text, title: "From \(request.file)", detail: request.text,
                                  trailing: request.text == "system" ? "" : found?.name ?? "Not installed", isCurrent: chosen == .file))
            }
            rows += (runner.installations?.versions ?? []).map { .init(id: $0.name, title: $0.name, detail: $0.source, toolTip: $0.folder.path, isCurrent: chosen == .version($0.name)) }
            if case .version(let name) = chosen, !rows.contains(where: { $0.id == name }) {
                rows.append(.init(id: name, title: name, trailing: "Not installed", isCurrent: true))
            }
            rows.append(.init(id: NodeChoice.shell.text, title: "Your Shell\u{2019}s", detail: "what a new terminal has", isCurrent: chosen == .shell || chosen == .file && runner.nodeRequest == nil))
            list.rows = rows
        }
        list.onChoose = { [weak self] row in
            guard let self else { return }
            dropdown?.close()
            runner.choose(NodeChoice(row.id))
            let branch = if case .branch(let name)? = model.head { " on \(name)" } else { "" }
            note((row.id == NodeChoice.file.text ? "Node.js " : row.id == NodeChoice.shell.text ? "Node.js of " : "Node.js ") + row.title + branch)
        }
        show()
        open(list, below: nodeButton, footer: "Use for All Branches") { [weak self] in
            guard let self else { return }
            runner.chooseNodeForAllBranches()
            note("This Node.js is used on all branches")
        }
        Task {
            await runner.readNode()
            show()
        }
    }
}
