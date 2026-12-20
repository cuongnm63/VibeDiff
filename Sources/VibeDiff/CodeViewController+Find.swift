import AppKit
import VibeDiffCore

/// What is searched for in the file on screen. `text` outlives the bar, so ⌘G goes on with it.
struct FindState {
    var text = ""
    /// Of the file on screen only, as it holds a second copy of the text; made when it is first needed.
    var index: FindIndex?
    var result = FindResult()
    var current: Int?
    /// Where typing looks from, so a longer text does not run ahead with every letter.
    var origin: Place?
    var focus: FocusMemory?

    /// A position in the rows with every fold open.
    struct Place: Comparable {
        let row: Int
        let half: Int
        let offset: Int

        init(row: Int, column: LineSide? = nil, offset: Int = 0) {
            self.row = row
            half = column == .new ? 1 : 0
            self.offset = offset
        }

        init(_ match: FindMatch) { self.init(row: match.row, column: match.column, offset: match.range.lowerBound) }

        static func < (a: Place, b: Place) -> Bool { (a.row, a.half, a.offset) < (b.row, b.half, b.offset) }
    }

    var matches: [FindMatch] { result.matches }
    var currentMatch: FindMatch? { current.map { matches[$0] } }

    func first(from place: Place) -> Int? { matches.firstIndex { Place($0) >= place } }
    func last(before place: Place) -> Int? { matches.lastIndex { Place($0) < place } }
}

// MARK: Find in file

extension CodeViewController {
    var isFindBarOpen: Bool { !findBar.isHidden }
    var canRepeatFind: Bool { !find.text.isEmpty }

    /// Opens the bar, or goes back to its field when it is open. A selection within one line becomes the text.
    func openFind() {
        // It looks in the text.
        if page != nil { togglePage(nil) }
        let wasOpen = isFindBarOpen
        if !wasOpen {
            find.focus = FocusMemory(view.window)
            setFindBar(open: true)
        }
        let selection = selectionToFind()
        if let selection { find.text = selection.text }
        findBar.field.stringValue = find.text
        view.window?.makeFirstResponder(findBar.field)
        findBar.field.currentEditor()?.selectAll(nil)
        guard !wasOpen || selection != nil else { return }
        find.origin = selection?.start ?? topPlace
        searchFromOrigin()
    }

    /// Leaves the current match selected, so it can be copied and ⌘G goes on from it.
    func closeFind() {
        guard isFindBarOpen else { return }
        let editor = findBar.field.currentEditor()
        let hasFocus = editor != nil && view.window?.firstResponder === editor
        if let match = find.currentMatch { select(match) }
        setFindBar(open: false)
        clearMatches()
        if hasFocus { find.focus?.restore(or: codeView) }
        find.focus = nil
    }

    func findTextChanged(_ text: String) {
        find.text = text
        if find.origin == nil { find.origin = find.currentMatch.map(FindState.Place.init) ?? topPlace }
        searchFromOrigin()
    }

    func stepFind(_ direction: ChangeNavigation.Direction) {
        guard let diff = codeView.diff, !find.text.isEmpty else { return }
        guard isFindBarOpen else { return stepClosedFind(direction, in: diff) }
        guard !find.matches.isEmpty else { return }
        let count = find.matches.count
        let target = switch (find.current, direction) {
        case (let current?, .next): (current + 1) % count
        case (let current?, .previous): (current + count - 1) % count
        case (nil, .next): find.first(from: topPlace) ?? 0
        case (nil, .previous): find.last(before: topPlace) ?? count - 1
        }
        find.origin = nil
        goToMatch(target)
    }

    /// With the bar closed the match is shown as the selection, and the selection is where the next search starts.
    private func stepClosedFind(_ direction: ChangeNavigation.Direction, in diff: FileDiff) {
        var state = FindState()
        state.result = index(of: diff).search(find.text, in: mode)
        guard !state.matches.isEmpty else { return onNothingFound() }
        let selected = codeView.ordered.map { (place($0.0), place($0.1)) }
        let target = direction == .next
            ? state.first(from: selected?.1 ?? topPlace) ?? 0
            : state.last(before: selected?.0 ?? topPlace) ?? state.matches.count - 1
        let match = state.matches[target]
        unfold(match)
        codeView.reveal(match)
        select(match)
    }

    private func searchFromOrigin() {
        find.result = codeView.diff.map { index(of: $0).search(find.text, in: mode) } ?? FindResult()
        let target = find.matches.isEmpty ? nil : find.first(from: find.origin ?? topPlace) ?? 0
        find.current = nil
        showMatches()
        if let target { goToMatch(target) }
    }

    private func goToMatch(_ index: Int) {
        find.current = index
        unfold(find.matches[index])
        codeView.highlights.current = find.matches[index]
        showCount()
        codeView.reveal(find.matches[index])
    }

    private func showMatches() {
        codeView.highlights = FindHighlights(found: find.result, current: find.currentMatch)
        showCount()
    }

    private func showCount() {
        findBar.count = if find.text.isEmpty || codeView.diff == nil {
            ""
        } else if find.matches.isEmpty {
            "No results"
        } else {
            "\(find.current.map { String($0 + 1) } ?? "\u{2013}")/\(find.matches.count)"
        }
    }

    private func index(of diff: FileDiff) -> FindIndex {
        if let index = find.index, index.diff == diff { return index }
        let index = makeIndex(diff)
        find.index = index
        return index
    }

    /// Nothing is on screen; only the text stays.
    func resetFind() {
        find.index = nil
        clearMatches()
    }

    private func clearMatches() {
        find.result = FindResult()
        find.current = nil
        find.origin = nil
        codeView.highlights = FindHighlights()
        showCount()
    }

    // MARK: After the rows changed

    /// Another file is on screen. Its first match in view becomes the current one, but no fold opens by itself.
    func findInNewFile() {
        guard isFindBarOpen, let diff = codeView.diff else { return dropOldIndex() }
        find.origin = nil
        find.result = index(of: diff).search(find.text, in: mode)
        showFirstMatchInView()
    }

    func showFirstMatchInView() {
        guard isFindBarOpen else { return }
        let top = topPlace
        find.current = find.matches.firstIndex { FindState.Place($0) >= top && shownRow(of: $0) != nil }
        showMatches()
    }

    /// The same file changed or is shown in another mode; `row` is the row of the current match before that.
    func findAgain(after previous: FileDiff, currentRow row: DiffRow?) {
        guard isFindBarOpen, let diff = codeView.diff else { return dropOldIndex() }
        let old = find.currentMatch
        find.origin = nil
        find.result = index(of: diff).search(find.text, in: mode)
        guard let old, let row else { return showFirstMatchInView() }
        find.current = nil
        if !find.matches.isEmpty {
            let target = diff.rowIndex(relocating: row, from: previous, in: diff.rows(in: mode, expanded: nil))
            let isSameDiff = previous == diff
            let sameText = find.matches.indices.filter { isSameDiff && find.matches[$0].isSameText(as: old) }
            let sameRow = find.matches.indices.filter { find.matches[$0].row == target && find.matches[$0].side == old.side }
            let candidates = sameText.isEmpty ? sameRow : sameText
            // A context line is there twice in split mode; from another mode the new version is the half to go to.
            let half = old.column ?? .new
            let distances = candidates.map { index in
                let match = find.matches[index]
                return (half: match.column ?? half == half ? 0 : 1, offset: abs(match.range.lowerBound - old.range.lowerBound), index: index)
            }
            find.current = distances.min { $0 < $1 }?.index ?? find.first(from: FindState.Place(row: target)) ?? 0
        }
        if let match = find.currentMatch { unfold(match) }
        showMatches()
    }

    /// With the bar closed nobody searches, but the text of an older version must not stay in memory.
    private func dropOldIndex() {
        if find.index?.diff != codeView.diff { find.index = nil }
    }

    /// The row of the current match in the rows with every fold open.
    var currentMatchRow: DiffRow? {
        guard isFindBarOpen, let match = find.currentMatch, let diff = find.index?.diff else { return nil }
        let rows = diff.rows(in: codeView.mode, expanded: nil)
        return rows.indices.contains(match.row) ? rows[match.row] : nil
    }

    func shownRow(of match: FindMatch) -> Int? {
        codeView.row(showing: CodeView.LineKey(side: match.side, line: match.line), in: match.column)
    }

    private func unfold(_ match: FindMatch) {
        guard shownRow(of: match) == nil else { return }
        if match.side == .new { return unfold(line: match.line) }
        let hidden = codeView.layout.all.firstIndex { $0.line(in: match.column).map { $0.side == .old && $0.line == match.line } ?? false }
        if let hidden { _ = shownRow(ofOrigin: hidden) }
    }

    // MARK: Places

    /// The row of `codeView.rows` as it is counted with every fold open.
    private func openRow(_ row: Int) -> Int {
        let row = codeView.layout.origin(of: row)
        return codeView.layout.all.prefix(row).reduce(row) { sum, row in
            if case .fold(_, let count) = row { sum + count - 1 } else { sum }
        }
    }

    private var topPlace: FindState.Place { FindState.Place(row: openRow(codeView.firstVisibleRow)) }

    private func place(_ position: TextPosition) -> FindState.Place {
        FindState.Place(row: openRow(position.row), column: codeView.selectionColumn.side, offset: position.utf16Offset)
    }

    private func selectionToFind() -> (text: String, start: FindState.Place)? {
        guard let (start, end) = codeView.ordered, start.row == end.row else { return nil }
        let text = codeView.selectedString
        return text.isEmpty ? nil : (text, place(start))
    }

    private func select(_ match: FindMatch) {
        guard let row = shownRow(of: match) else { return }
        if let column = match.column { codeView.selectionSide = column }
        codeView.setSelection(from: TextPosition(row: row, utf16Offset: match.range.lowerBound),
                              to: TextPosition(row: row, utf16Offset: match.range.upperBound))
    }
}
