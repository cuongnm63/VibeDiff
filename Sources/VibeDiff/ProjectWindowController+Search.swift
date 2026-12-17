import AppKit
import VibeDiffCore

extension ProjectModel.Baseline {
    var title: String {
        switch self {
        case .uncommitted: "Uncommitted"
        case .sinceOpened: "Since Opened"
        }
    }
}

// MARK: Search and comparison baseline

extension ProjectWindowController {
    /// Connects the panel, the bar and the baseline control with the model.
    func setUpSearch() {
        searchPanel.onOpen = { [weak self] match in
            guard let self else { return }
            searchPanel.close(restoringFocus: false)
            model.open(path: match.path, line: match.line)
            code.focus()
        }
        baselineControl.addItems(withTitles: ProjectModel.Baseline.allCases.map(\.title))
        baselineControl.target = self
        baselineControl.action = #selector(baselineControlChanged(_:))
        baselineControl.setAccessibilityLabel("Compare with")
        showBaseline()
    }

    @objc func showSearchPanel(_ sender: Any?) { searchPanel.open(over: code.view) }

    @objc func showFindBar(_ sender: Any?) {
        searchPanel.close(restoringFocus: true)
        code.openFind()
    }

    @objc func findNextMatch(_ sender: Any?) { code.stepFind(.next) }
    @objc func findPreviousMatch(_ sender: Any?) { code.stepFind(.previous) }

    @objc func chooseBaseline(_ sender: NSMenuItem) { setBaseline(ProjectModel.Baseline.allCases[sender.tag]) }
    @objc private func baselineControlChanged(_ sender: NSPopUpButton) { setBaseline(ProjectModel.Baseline.allCases[sender.indexOfSelectedItem]) }

    private func setBaseline(_ baseline: ProjectModel.Baseline) {
        model.baseline = baseline
        showBaseline()
    }

    func showBaseline() {
        baselineControl.selectItem(at: ProjectModel.Baseline.allCases.firstIndex(of: model.baseline) ?? 0)
        let opened = switch model.openedRevision {
        case .commit(let commit): "changes since commit \(commit.prefix(7)), the latest one when this window was opened"
        case .noCommits: "every file, because there was no commit when this window was opened"
        case nil: "changes since the latest commit when this window was opened"
        }
        let tooltip = "Uncommitted: changes since the latest commit\nSince Opened: \(opened)"
        if baselineControl.toolTip != tooltip { baselineControl.toolTip = tooltip }
    }

    func validateSearchItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return code.canRepeatFind
        case #selector(chooseBaseline(_:)):
            item.state = ProjectModel.Baseline.allCases[item.tag] == model.baseline ? .on : .off
            return true
        default: return true
        }
    }
}
