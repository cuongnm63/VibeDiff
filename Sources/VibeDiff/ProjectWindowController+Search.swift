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
            openFile(match.path, line: match.line)
        }
        searchPanel.onOpenFile = { [weak self] path in
            self?.searchPanel.close(restoringFocus: false)
            self?.openFile(path, line: nil)
        }
        searchPanel.findFiles = { [weak model] text in
            guard let query = FileQuery(text), let tree = try? await model?.allFiles() else { return [] }
            return await tree.files(matching: query, limit: 100)
        }
        searchPanel.makePreview = { [weak self] in self?.makePreview(mode: .full) }
        searchPanel.openFolder = { [weak model] in ((model?.selection?.path ?? "") as NSString).deletingLastPathComponent }
        baselineControl.addItems(withTitles: ProjectModel.Baseline.allCases.map(\.title))
        // The closed control shows its own short title, not the one of the menu entry.
        (baselineControl.cell as? NSPopUpButtonCell)?.usesItemFromMenu = false
        baselineControl.target = self
        baselineControl.action = #selector(baselineControlChanged(_:))
        baselineControl.setAccessibilityLabel("Compare with")
        // Wide enough for every title, so the toolbar stays still when the choice changes.
        let widths = ProjectModel.Baseline.allCases.map { baseline in
            showClosedTitle(baseline)
            return baselineControl.intrinsicContentSize.width
        }
        baselineControl.widthAnchor.constraint(equalToConstant: widths.max() ?? 0).isActive = true
        showBaseline()
    }

    @objc func showSearchPanel(_ sender: Any?) {
        dropdown?.close()
        finder.close(restoringFocus: true)
        // What is selected in the code is what one looks for.
        let selected = code.codeView.selectedString
        if !searchPanel.isOpen, window?.firstResponder === code.codeView, !selected.isEmpty, !selected.contains(where: \.isNewline) { searchPanel.field.stringValue = selected }
        if let content = window?.contentView { searchPanel.open(over: content) }
    }

    @objc func showFindBar(_ sender: Any?) {
        for floating in [finder, searchPanel] as [FloatingPanel] { floating.close(restoringFocus: true) }
        code.openFind()
    }

    @objc func findNextMatch(_ sender: Any?) { code.stepFind(.next) }
    @objc func findPreviousMatch(_ sender: Any?) { code.stepFind(.previous) }

    @objc func chooseBaseline(_ sender: NSMenuItem) { setBaseline(ProjectModel.Baseline.allCases[sender.tag]) }
    @objc private func baselineControlChanged(_ sender: NSPopUpButton) { setBaseline(ProjectModel.Baseline.allCases[sender.indexOfSelectedItem]) }

    func setBaseline(_ baseline: ProjectModel.Baseline) {
        model.baseline = baseline
        showBaseline()
    }

    func showBaseline() {
        let (detail, opened) = switch model.openedRevision {
        case .commit(let commit): (" (\(commit.prefix(7)))", "changes since commit \(commit.prefix(7)), the latest one when this window was opened")
        case .noCommits: (" (no commit yet)", "every file, because there was no commit when this window was opened")
        case nil: ("", "changes since the latest commit when this window was opened")
        }
        baselineControl.item(at: 1)?.title = ProjectModel.Baseline.sinceOpened.title + detail
        baselineControl.selectItem(at: ProjectModel.Baseline.allCases.firstIndex(of: model.baseline) ?? 0)
        showClosedTitle(model.baseline)
        let tooltip = "Uncommitted: changes since the latest commit\nSince Opened: \(opened)"
        if baselineControl.toolTip != tooltip { baselineControl.toolTip = tooltip }
    }

    private func showClosedTitle(_ baseline: ProjectModel.Baseline) {
        (baselineControl.cell as? NSPopUpButtonCell)?.menuItem = NSMenuItem(title: baseline.title, action: nil, keyEquivalent: "")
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
