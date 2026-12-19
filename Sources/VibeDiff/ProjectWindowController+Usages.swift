import AppKit
import VibeDiffCore

// MARK: Who uses a function, and collapsing

extension ProjectWindowController {
    func setUpUsages() {
        code.usageCounter.find = { [weak model] in
            guard let model else { throw CancellationError() }
            return try await model.usages(of: $0, in: $1, path: $2)
        }
        model.onRefreshed = { [weak self] in
            self?.code.usageCounter.filesChanged()
            (self?.panel.shown as? GitLogViewController)?.refresh()
        }
        code.codeView.onShowUsages = { [weak self] line, area in self?.showUsages(line: line, area: area) }
    }

    private func showUsages(line: Int, area: NSRect) {
        guard let (definition, usages) = code.usageCounter.usages(atLine: line), let window else { return }
        dropdown?.close()
        let list = FilterListView(twoLines: true, label: "Usages of \(definition.name)")
        list.rows = usages.shown.enumerated().map { index, usage in
            let place = "\(usage.path):\(usage.line)"
            return .init(id: String(index), title: usage.text, detail: usage.caller.map { "\($0)  \u{00B7}  \(place)" } ?? place, toolTip: place)
        }
        let hidden = usages.count - usages.shown.count
        let panel = DropdownPanel(list: list, footer: hidden > 0 ? "\(hidden) more are not listed" : nil)
        list.onChoose = { [weak self, weak panel] row in
            panel?.close()
            guard let index = Int(row.id) else { return }
            self?.openFile(usages.shown[index].path, line: usages.shown[index].line)
        }
        dropdown = panel
        let anchor = code.codeView.usageAnchor
        anchor.frame = area
        panel.open(below: anchor, of: window)
    }

    @objc func collapseBlock(_ sender: Any?) { code.collapseAtSelection() }
    @objc func expandBlock(_ sender: Any?) { code.expandAtSelection() }
    @objc func collapseAllBlocks(_ sender: Any?) { code.collapseAll() }
    @objc func expandAllBlocks(_ sender: Any?) { code.expandAll() }
}
