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
            self?.runner.refreshNode()
            self?.code.usageCounter.filesChanged()
            (self?.panel.shown as? GitLogViewController)?.refresh()
            (self?.historyPanel?.contentViewController as? HistoryPopup)?.log.refresh()
        }
        code.codeView.onShowUsages = { [weak self] line, area in self?.showUsages(line: line, area: area) }
    }

    func showUsages(line: Int, area: NSRect) {
        guard let (definition, usages) = code.usageCounter.usages(atLine: line) else { return }
        let hidden = usages.count - usages.shown.count
        showPlaces(usages.shown.map { ($0.path, $0.line, $0.text, $0.caller) }, title: "Usages of \(definition.name)", name: definition.name, footer: hidden > 0 ? "\(hidden) more are not listed" : nil,
                   from: line, area: area)
    }

    /// A list of places in the code below `area`. `line` is the one that Back returns to, from 0.
    func showPlaces(_ places: [(path: String, line: Int, text: String, caller: String?)], title: String, name: String, footer: String? = nil, from line: Int, area: NSRect) {
        guard let window else { return }
        dropdown?.close()
        let list = FilterListView(twoLines: true, label: title)
        list.holdsCode = true
        list.rows = places.enumerated().map { index, item in
            let place = "\(item.path):\(item.line)"
            return .init(id: String(index), title: item.text, detail: item.caller.map { "\($0)  \u{00B7}  \(place)" } ?? place, toolTip: place,
                         icon: .file(item.path), code: .init(language: Language(path: item.path), name: name))
        }
        let panel = DropdownPanel(list: list, width: 640, footer: footer)
        list.onChoose = { [weak self, weak panel] row in
            panel?.close()
            if let index = Int(row.id) { self?.go(to: places[index].path, line: places[index].line, from: line) }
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
