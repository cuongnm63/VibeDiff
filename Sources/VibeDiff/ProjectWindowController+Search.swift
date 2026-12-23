import AppKit
import VibeDiffCore

// MARK: Search

extension ProjectWindowController {
    /// Connects the panel with the model.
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
        searchPanel.root = { [weak model] in model?.root }
        searchPanel.openFolder = { [weak model] in ((model?.selection?.path ?? "") as NSString).deletingLastPathComponent }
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
        shownCode.openFind()
    }

    /// That of the pull request while its files are on screen.
    private var shownCode: CodeViewController { isReviewing ? reviewScreen.review?.shownDiff?.preview.code ?? code : code }

    @objc func findNextMatch(_ sender: Any?) { shownCode.stepFind(.next) }
    @objc func findPreviousMatch(_ sender: Any?) { shownCode.stepFind(.previous) }

    func validateSearchItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return code.canRepeatFind
        default: return true
        }
    }
}
