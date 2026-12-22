import AppKit
import VibeDiffCore

/// A change that is open without a click, in the room that the code leaves below its lines.
final class OpenChange: NSView {
    let content: ChangeViewController

    init(_ content: ChangeViewController) {
        self.content = content
        super.init(frame: content.view.bounds)
        addSubview(content.view)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    // It lies in the code, which would move the caret.
    override func mouseDown(with event: NSEvent) {}
}

extension CodeView {
    static let changeMargin: CGFloat = 4

    /// New lines stand in the file itself, so there is nothing to show about them.
    var openMarks: [ChangeMark] { opensChanges ? changeMarks.filter { $0.kind != .added && !hiddenChanges.contains($0.index) } : [] }

    func roomHeight(of mark: ChangeMark) -> CGFloat {
        guard let diff, diff.hunks.indices.contains(mark.index) else { return 0 }
        return ChangeViewController.height(of: diff.hunks[mark.index], lineHeight: lineHeight) + 2 * Self.changeMargin
    }

    /// Where the open changes belong that reach into `heights`.
    func openAreas(in heights: ClosedRange<CGFloat>) -> [(mark: ChangeMark, y: CGFloat)] {
        var used: [Int: CGFloat] = [:]
        return openMarks.compactMap { mark in
            // Below a closed block two of them can share a boundary.
            let row = mark.rows.upperBound, height = roomHeight(of: mark), y = top(ofRow: row) - gap(above: row) + used[row, default: 0]
            used[row, default: 0] += height
            return y + height >= heights.lowerBound && y <= heights.upperBound ? (mark, y + Self.changeMargin) : nil
        }
    }
}

extension CodeViewController {
    @objc func toggleOpensChanges(_ sender: Any?) {
        codeView.hiddenChanges = []
        opensChanges = changesBox.state == .on
        onOpensChanges?(opensChanges)
        showOpenChanges()
    }

    /// After whatever is going on now, such as the rest of a scroll.
    func showOpenChangesSoon() {
        guard !isFollowing else { return }
        isFollowing = true
        Task { [weak self] in
            self?.isFollowing = false
            self?.showOpenChanges()
        }
    }

    /// Only those in view and a little beyond exist.
    func showOpenChanges() {
        changesBox.isHidden = onOpensChanges == nil || !isShowingCode || page != nil || codeView.changeMarks.isEmpty
        guard let diff = codeView.diff, !codeView.openMarks.isEmpty else { return closeOpenChanges() }
        let visible = codeView.visibleRect, width = openWidth
        let wanted = codeView.openAreas(in: (visible.minY - 300)...(visible.maxY + 300))
        for (index, box) in openChanges where box.frame.width != width || !wanted.contains(where: { $0.mark.index == index }) { close(box, index) }
        for (mark, _) in wanted where openChanges[mark.index] == nil {
            let new = OpenChange(content(for: mark, of: diff, width: width))
            openChanges[mark.index] = new
            codeView.addSubview(new)
        }
        placeOpenChanges(wanted)
    }

    /// Down with the text, but not sideways.
    func placeOpenChanges(_ areas: [(mark: CodeView.ChangeMark, y: CGFloat)]? = nil) {
        guard !openChanges.isEmpty else { return }
        let x = codeView.visibleRect.minX + openLeft
        for (mark, y) in areas ?? codeView.openAreas(in: -CGFloat.infinity...CGFloat.infinity) { openChanges[mark.index]?.setFrameOrigin(NSPoint(x: x, y: y)) }
    }

    private func content(for mark: CodeView.ChangeMark, of diff: FileDiff, width: CGFloat) -> ChangeViewController {
        let marks = codeView.changeMarks, place = marks.firstIndex(of: mark) ?? 0
        let content = ChangeViewController(diff, hunk: diff.hunks[mark.index], place: (place, marks.count), width: width, colors: codeView.colorSource)
        content.onStep = { [weak self] step in
            if let self, codeView.changeMarks.indices.contains(place + step) { goToOpenChange(codeView.changeMarks[place + step].index) }
        }
        content.onShowDiff = { [weak self] in self?.showAllChanges() }
        content.onHide = { [weak self] in
            self?.codeView.hiddenChanges.insert(mark.index)
            self?.codeView.placeGaps()
            self?.showOpenChanges()
        }
        return content
    }

    /// With what is open below its lines.
    func goToOpenChange(_ index: Int) {
        closeChange()
        if codeView.hiddenChanges.remove(index) != nil { codeView.placeGaps() }
        goToChange(index)
        showWholeChange()
        showOpenChanges()
    }

    /// Scrolls the change that is marked so far that its open box is in view too, if both fit.
    func showWholeChange() {
        guard let marked = codeView.markedChange, let mark = codeView.openMarks.first(where: { $0.rows == marked }) else { return }
        let top = codeView.area(of: mark).minY - codeView.coveredHeight(above: min(mark.rows.lowerBound, codeView.rows.count - 1)), visible = codeView.visibleRect
        guard let bottom = codeView.openAreas(in: -CGFloat.infinity...CGFloat.infinity).first(where: { $0.mark == mark }).map({ $0.y + codeView.roomHeight(of: mark) }) else { return }
        if top < visible.minY || bottom > visible.maxY { codeView.scrollTo(y: max(0, min(top, max(visible.minY, bottom - visible.height)))) }
    }

    func closeOpenChanges() { for (index, box) in openChanges { close(box, index) } }

    private func close(_ box: OpenChange, _ index: Int) {
        openChanges[index] = nil
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: box) == true
        box.removeFromSuperview()
        if hadFocus { view.window?.makeFirstResponder(codeView) }
    }

    private var openLeft: CGFloat { codeView.columns.last?.textMinX ?? 0 }
    private var openWidth: CGFloat { max(200, min(760, codeView.viewportSize.width - openLeft - ChangeRuler.width - 6)).rounded() }
}
