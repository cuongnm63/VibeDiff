import AppKit
import VibeDiffCore

// MARK: Collapsing functions and other blocks

extension CodeViewController {
    private var blocks: [CodeBlock] { syntax.newTree?.outline.blocks ?? [] }
    var canCollapse: Bool { isShowingCode && !codeView.blocks.isEmpty }
    var hasCollapsed: Bool { !collapsed.isEmpty }

    func toggleBlock(header: Int) {
        if let index = collapsed.firstIndex(where: { $0.lowerBound == header + 1 }) {
            collapsed.remove(at: index)
        } else if let block = codeView.blocks[header] {
            collapsed.append(block.hidden)
        }
        showCollapsed()
    }

    /// Functions, or every block of a file without any, such as a style sheet.
    func collapseAll() {
        let functions = blocks.filter(\.isFunction)
        collapsed = (functions.isEmpty ? blocks : functions).map(\.hidden)
        showCollapsed()
    }

    func expandAll() {
        collapsed = []
        showCollapsed()
    }

    /// Around the place that was clicked last.
    func collapseAtSelection() {
        guard let line = clickedLine else { return }
        let around = blocks.filter { ($0.header..<$0.hidden.upperBound).contains(line) && !collapsed.contains($0.hidden) }
        guard let block = around.min(by: { $0.hidden.count < $1.hidden.count }) else { return }
        collapsed.append(block.hidden)
        showCollapsed()
        // What was clicked is hidden now; the next press goes on from the line that is left.
        if let row = codeView.row(showing: CodeView.LineKey(side: .new, line: block.header), in: codeView.selectionColumn.side) {
            codeView.setSelection(from: TextPosition(row: row, utf16Offset: 0), to: TextPosition(row: row, utf16Offset: 0))
        }
    }

    func expandAtSelection() {
        guard let line = clickedLine, let index = collapsed.firstIndex(where: { $0.lowerBound == line + 1 }) else { return }
        collapsed.remove(at: index)
        showCollapsed()
    }

    private var clickedLine: Int? {
        guard let head = codeView.head, codeView.rows.indices.contains(head.row) else { return nil }
        return codeView.rows[head.row].newLine
    }

    /// The line at the top stays there, or the one above the block that hides it now.
    private func showCollapsed() {
        guard let diff = codeView.diff else { return }
        let top = codeView.layout.origin(of: codeView.firstVisibleRow), offset = codeView.firstVisibleOffset
        showExpanded(diff)
        let row = codeView.layout.row(ofOrigin: top)
        let isHidden = codeView.layout.origin(of: row) != top
        codeView.scrollToRow(isHidden ? max(0, row - 1) : row, offset: isHidden ? 0 : offset)
    }

    /// Opens whatever hides a row of `layout.all`, or the boundary above it, and tells where it is then.
    func shownRow(ofOrigin origin: Int) -> Int {
        while let lines = codeView.layout.lines(hiding: origin) {
            collapsed.removeAll { $0 == lines }
            showCollapsed()
        }
        return codeView.layout.row(ofOrigin: origin)
    }

    /// After the text changed: a block may reach further now, or be gone. Returns whether that made a difference.
    @discardableResult
    func matchCollapsed() -> Bool {
        guard !collapsed.isEmpty, syntax.newTree != nil else { return false }
        let byHeader = Dictionary(blocks.map { ($0.header, $0.hidden) }) { first, _ in first }
        let matched = collapsed.compactMap { byHeader[$0.lowerBound - 1] }
        defer { collapsed = matched }
        return matched != collapsed
    }

    /// The trees are there, or others.
    func showStructure(isTyping: Bool = false) {
        codeView.scopes = syntax.newTree?.outline.definitions.filter { $0.lastLine > $0.line } ?? []
        codeView.blocks = Dictionary(blocks.map { ($0.header, $0) }) { first, _ in first }
        // The project around an old version is not the one it was used in.
        usageCounter.show(model.selection?.revision == nil ? syntax.newTree : nil, path: model.selection?.path ?? "", isTyping: isTyping)
    }

    func treesArrived() {
        codeView.invalidateColors()
        for box in openChanges.values { box.content.codeView?.invalidateColors() }
        if matchCollapsed() { showCollapsed() }
        showStructure()
    }
}
