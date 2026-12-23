import AppKit
import VibeDiffCore

private final class ThemedView: NSView {
    let drawsSeparator: Bool

    init(drawsSeparator: Bool = false) {
        self.drawsSeparator = drawsSeparator
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    // Without the separator it is one color, which a layer shows without a bitmap: about 17 MB for a whole pane.
    override var wantsUpdateLayer: Bool { !drawsSeparator }

    override func updateLayer() {
        layer?.backgroundColor = Theme.background.cgColor
    }

    override func draw(_ dirtyRect: NSRect) {
        // The dirty area can be the whole pane, and the bitmap grows with what is drawn.
        Theme.background.setFill()
        bounds.fill()
        Theme.hairline.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// The middle pane: a header with the path and counts above the diff, or a centered message.
final class CodeViewController: NSViewController {
    static let headerHeight: CGFloat = 32
    static let rowsAboveFirstChange = 3

    let model: ProjectModel
    let codeView = CodeView(frame: .zero)
    private(set) lazy var sticky = StickyLines(code: codeView)
    /// A Markdown file as it reads, over the code; only there while it is shown.
    private(set) var page: MarkdownPage?
    let pageButton = IconButton("doc.richtext", "Show as a Page", size: 24, pointSize: 13)
    /// By file, what was chosen by hand.
    private var pageChoices: [String: Bool] = [:]
    private(set) lazy var ruler = ChangeRuler(code: codeView)
    var changePanel: ChangePanel?
    /// Where the code was when it opened.
    var changeOrigin = NSPoint.zero
    /// Whether the changes are open without a click on their marks.
    var opensChanges = false {
        didSet {
            changesBox.state = opensChanges ? .on : .off
            codeView.opensChanges = opensChanges
        }
    }
    /// Whoever keeps that choice; without it there is none.
    var onOpensChanges: ((Bool) -> Void)?
    let changesBox = NSButton(checkboxWithTitle: "Show changes", target: nil, action: nil)
    /// By the diff's hunks.
    var openChanges: [Int: OpenChange] = [:]
    var isFollowing = false
    /// Whoever keeps the choice; without it only the mode changes.
    var onChooseMode: ((DiffMode) -> Void)?
    let scrollView = NSScrollView()
    let findBar = FindBar()
    private var findBarHeight: NSLayoutConstraint?
    var find = FindState()
    var makeIndex: (FileDiff) -> FindIndex = { FindIndex($0) }
    /// Called when a repeated search finds nothing.
    var onNothingFound: () -> Void = { NSSound.beep() }
    private let pathLabel = NSTextField(labelWithString: "")
    private let countsLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let header = ThemedView(drawsSeparator: true)
    /// See `ChangedFile.id`.
    private var shownPath: String?
    private var shownDiff: FileDiff?
    private var expandedRanges: [Range<Int>] = []
    /// The lines that collapsed blocks hide.
    var collapsed: [Range<Int>] = []
    let usageCounter = UsageCounter()
    /// What Extend Selection did last, for taking it back.
    var selectionSteps: [SelectionStep] = []
    /// By line, where the names are that nothing uses.
    private var unused: [Int: Range<Int>] = [:]
    let syntax: SyntaxColors
    private var waiting: (path: String, diff: FileDiff)?
    /// See CodeViewController+Edit.
    var canType = false
    var histories: [String: EditHistory] = [:]
    var onTyped: () -> Void = {}
    var onCannotType: (String) -> Void = { _ in }
    /// Where files that have a tab were left.
    private var places: [String: Place] = [:]
    var keepsPlace: (String) -> Bool = { _ in false }
    private var pendingArrival: (path: String, change: Arrival)?

    private struct Place {
        let top: DiffRow
        let offset: CGFloat
        let expandedRanges: [Range<Int>]
        let collapsed: [Range<Int>]
        let caret: (key: CodeView.LineKey, utf16Offset: Int)?
    }

    /// Which change of a file that is about to load the keyboard wants to land on.
    enum Arrival { case first, last }

    /// The mode on screen. Setting it is a choice by hand, also while a search result is shown in full file mode.
    var mode: DiffMode {
        get { visitsLine ? .full : chosenMode }
        set {
            let before = mode
            chosenMode = newValue
            visitsLine = false
            if mode != before { changeMode() }
        }
    }
    private var chosenMode: DiffMode
    /// From opening a line until another file or mode is chosen: full file mode without it being the choice.
    private(set) var visitsLine = false
    private var lineRequest: LineRequest?
    private var pendingLine: LineRequest?
    /// Marked wherever it is, when a line is shown.
    var markedText: String?
    private(set) var isShowingCode = false
    var message: String? { messageLabel.isHidden ? nil : messageLabel.stringValue }
    var headerPath: String { pathLabel.stringValue }
    var headerCounts: NSAttributedString { countsLabel.attributedStringValue }
    /// True while a file that was asked for by key is on its way to the screen.
    var isPreparing: Bool { waiting != nil || pendingArrival != nil }

    init(model: ProjectModel, mode: DiffMode = .unified, syntax: SyntaxColors = SyntaxColors()) {
        self.model = model
        chosenMode = mode
        self.syntax = syntax
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = ThemedView()
        pathLabel.font = .systemFont(ofSize: 13, weight: .medium)
        pathLabel.textColor = Theme.text
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countsLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        countsLabel.setContentHuggingPriority(.required, for: .horizontal)
        countsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = .systemFont(ofSize: 14)

        scrollView.documentView = codeView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        codeView.onExtendSelection = { [weak self] grows in if grows { self?.extendSelection() } else { self?.shrinkSelection() } }
        codeView.onToggleFold = { [weak self] id in self?.expand(id) }
        codeView.colorSource = { [weak self] side, lines in
            guard let self else { return [] }
            var colors = syntax.colors(side: side, lines: lines)
            guard side == .new, !unused.isEmpty, colors.count == lines.count else { return colors }
            for (index, line) in lines.enumerated() { if let name = unused[line] { colors[index].append(ColoredRange(range: name, color: Theme.unused)) } }
            return colors
        }
        syntax.onChange = { [weak self] in self?.treesArrived() }
        codeView.onToggleBlock = { [weak self] in self?.toggleBlock(header: $0) }
        codeView.linkSource = { [weak self] in self?.link(line: $0, utf16Offset: $1) }
        usageCounter.onChange = { [weak self] in
            guard let self else { return }
            codeView.usageHints = usageCounter.hints
            let found = usageCounter.unused
            guard found != unused else { return }
            unused = found
            codeView.invalidateColors()
        }
        findBar.isHidden = true
        findBar.field.onChange = { [weak self] in self?.findTextChanged($0) }
        findBar.onStep = { [weak self] in self?.stepFind($0) }
        findBar.onClose = { [weak self] in self?.closeFind() }

        pageButton.isHidden = true
        pageButton.target = self
        pageButton.action = #selector(togglePage(_:))
        changesBox.isHidden = true
        changesBox.font = .systemFont(ofSize: 13)
        changesBox.refusesFirstResponder = true
        changesBox.toolTip = "Show What Was There Without a Click on the Mark"
        changesBox.target = self
        changesBox.action = #selector(toggleOpensChanges(_:))
        let trailing = NSStackView(views: [countsLabel, changesBox, pageButton])
        trailing.spacing = 12
        trailing.setHuggingPriority(.required, for: .horizontal)
        for subview in [pathLabel, trailing] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(subview)
        }
        let barHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        findBarHeight = barHeight
        codeView.onScroll = { [weak self] in
            self?.sticky.update()
            self?.ruler.update()
            self?.codeScrolled()
        }
        codeView.onOpenChange = { [weak self] in self?.openChange($0) }
        ruler.onChoose = { [weak self] in
            self?.goToChange($0, centers: true)
            self?.focus()
        }
        sticky.onChoose = { [weak self] in self?.goToSticky($0) }
        for subview in [header, findBar, scrollView, sticky, ruler, messageLabel] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            pathLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            pathLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: pathLabel.trailingAnchor, constant: 12),
            trailing.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            trailing.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            findBar.topAnchor.constraint(equalTo: header.bottomAnchor),
            findBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            barHeight,
            scrollView.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sticky.topAnchor.constraint(equalTo: scrollView.topAnchor),
            sticky.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            sticky.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -ChangeRuler.width),
            ruler.topAnchor.constraint(equalTo: scrollView.topAnchor),
            ruler.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            // Beside a scroll bar that is always there.
            ruler.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            ruler.widthAnchor.constraint(equalToConstant: ChangeRuler.width),
            messageLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: Self.headerHeight / 2),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -48),
        ])
        view = root
        update()
    }

    /// Called by the window controller after every model update.
    func update() {
        // The old file must not be laid out again in the mode of the next one.
        if let shownPath, shownPath != model.selection?.id {
            notePlace(of: shownPath)
            if keepsPlace(shownPath) { syntax.keep() }
            dropContent()
        }
        follow(model.lineRequest)
        apply(selection: model.selection, loaded: model.loaded, hasChanges: model.hasList ? !model.files.isEmpty : nil,
              failed: model.selectionFailure != nil, listError: model.errorMessage)
    }

    private func notePlace(of path: String) {
        let rows = codeView.rows, row = codeView.firstVisibleRow
        guard rows.indices.contains(row), keepsPlace(path) else { return }
        places[path] = Place(top: rows[row], offset: codeView.firstVisibleOffset, expandedRanges: expandedRanges, collapsed: collapsed,
                             caret: codeView.caretLine)
    }

    func forgetPlace(of path: String) {
        (places[path], histories[path]) = (nil, nil)
        syntax.forget(path)
        usageCounter.forget(path)
        model.forget(path)
    }

    private func follow(_ request: LineRequest?) {
        guard request != lineRequest else { return }
        lineRequest = request
        pendingLine = request
        if request == nil { codeView.markedLine = nil }
        // A line is one of the text.
        if let request, request.line != nil { pageChoices[request.path] = false }
        let before = mode
        visitsLine = request != nil && request?.showsWhole ?? visitsLine
        if mode != before { changeMode() }
    }

    /// `hasChanges` is nil before the first list. `failed` says that the selected file could not be loaded, so it will not arrive.
    /// `listError`, why there is no new list, is shown when no file is selected.
    func apply(selection: ChangedFile?, loaded: LoadedFile?, hasChanges: Bool?, failed: Bool = false, listError: String? = nil) {
        guard isViewLoaded else { return }
        defer {
            showPage(selection, loaded)
            showOpenChangesSoon()
        }
        if failed || pendingArrival?.path != selection?.id { pendingArrival = nil }
        guard let file = selection else {
            showHeader(nil)
            showMessage(listError ?? hasChanges.map { $0 ? "Select a file" : "No changes" })
            return
        }
        showHeader(file, hunks: nil)
        switch loaded {
        case nil:
            dropContent()
            showCode(false)
            messageLabel.isHidden = true
        case .message(let text):
            showMessage(text)
        case .diff(let loaded):
            let types = types(in: file), diff = types ? loaded.orEmptyLine : loaded
            codeView.onEdit = types ? { [weak self] in self?.change($0, from: $1, selecting: $2) } : nil
            showHeader(file, hunks: diff.hunks)
            if diff.old.count == 0, diff.new.count == 0 {
                showMessage("Empty file")
            } else if diff.hunks.isEmpty, lineRequest == nil, file.status != .unchanged, !model.isEdited {
                showMessage("No content changes")
            } else {
                show(diff, of: file)
                if waiting == nil { showPendingLine() }
            }
        }
    }

    // MARK: Markdown

    /// One without changes reads better as a page; of a changed one the changes come first.
    private func showPage(_ file: ChangedFile?, _ loaded: LoadedFile?) {
        guard let file, isShowingCode, case .diff(let diff)? = loaded, MarkdownPage.canShow(file.path), diff.new.count > 0 else {
            pageButton.isHidden = true
            return removePage()
        }
        let shows = pageChoices[file.id] ?? diff.hunks.isEmpty
        pageButton.isHidden = false
        pageButton.isOpen = shows
        pageButton.toolTip = shows ? "Show the Text" : "Show as a Page"
        guard shows else { return removePage() }
        if page == nil {
            let new = MarkdownPage()
            new.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(new, positioned: .below, relativeTo: messageLabel)
            NSLayoutConstraint.activate([
                new.topAnchor.constraint(equalTo: scrollView.topAnchor), new.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
                new.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor), new.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            ])
            page = new
            if view.window?.firstResponder === codeView { view.window?.makeFirstResponder(new.textView) }
        }
        page?.show(diff.new.text, of: file.id)
    }

    private func removePage() {
        guard let page else { return }
        let hadFocus = view.window?.firstResponder === page.textView
        self.page = nil
        page.stop()
        page.removeFromSuperview()
        if hadFocus { view.window?.makeFirstResponder(codeView) }
    }

    @objc func togglePage(_ sender: Any?) {
        guard !pageButton.isHidden, let id = shownPath ?? waiting?.path else { return }
        pageChoices[id] = page == nil
        update()
        focus()
    }

    private func showMessage(_ text: String?) {
        pendingArrival = nil
        dropContent()
        showCode(false)
        messageLabel.stringValue = text ?? ""
        messageLabel.isHidden = text == nil
    }

    // The scroll view is never hidden: hiding the view that has the keyboard focus would move the focus to another pane.
    private func showCode(_ visible: Bool) {
        isShowingCode = visible
    }

    private func dropContent() {
        waiting = nil
        closeChange()
        closeOpenChanges()
        codeView.hiddenChanges = []
        syntax.clear()
        usageCounter.clear()
        if shownDiff != nil || shownPath != nil {
            codeView.clear()
            shownDiff = nil
            shownPath = nil
            expandedRanges = []
            collapsed = []
        }
        resetFind()
    }

    private func showHeader(_ file: ChangedFile?, hunks: [Hunk]? = nil) {
        header.isHidden = file == nil
        guard let file else { return }
        pathLabel.stringValue = (file.oldPath.map { "\($0) \u{2192} \(file.path)" } ?? file.path) + (file.revision.map { " \($0.label)" } ?? "")
        guard let hunks, !hunks.isEmpty else {
            countsLabel.attributedStringValue = NSAttributedString()
            return
        }
        let added = hunks.reduce(0) { $0 + $1.new.count }
        let removed = hunks.reduce(0) { $0 + $1.old.count }
        let counts = NSMutableAttributedString()
        counts.append(NSAttributedString(string: "+\(added)", attributes: [.foregroundColor: Theme.addedMark]))
        counts.append(NSAttributedString(string: "  "))
        counts.append(NSAttributedString(string: "\u{2212}\(removed)", attributes: [.foregroundColor: Theme.removedMark]))
        countsLabel.attributedStringValue = counts
    }

    private func show(_ diff: FileDiff, of file: ChangedFile) {
        messageLabel.isHidden = true
        showCode(true)
        if waiting?.path == file.id, waiting?.diff == diff { return }
        if file.id == shownPath, shownDiff == diff {
            // Back to the shown version while another one waits for its parse: that parse is dropped and the
            // shown version's trees are kept or rebuilt. With nothing waiting, a parse in flight must go on.
            guard waiting != nil else { return }
            waiting = nil
            syntax.prepare(diff: diff, path: file.path, oldPath: file.oldPath) { [weak self] in
                // Rows drawn while the trees were gone are cached without colors.
                self?.treesArrived()
            }
            return
        }
        waiting = (file.id, diff)
        syntax.prepare(diff: diff, path: file.path, oldPath: file.oldPath) { [weak self] in
            self?.present(diff, of: file)
        }
    }

    /// The version on screen, unless another one is on its way there.
    func typedDiff(of file: ChangedFile) -> FileDiff? { file.id == shownPath && waiting == nil ? shownDiff : nil }

    /// Shows what typing made of the file, with its colors.
    func showTyped(_ edit: TextEdit, _ diff: FileDiff, of file: ChangedFile) {
        guard let previous = shownDiff else { return }
        // A file that was open as a whole does not fold around its first change.
        if previous.hunks.isEmpty { expandedRanges = [0..<max(1, diff.new.count)] }
        var isShown = false
        syntax.follow(edit, from: previous.new, to: diff, path: file.path, oldPath: file.oldPath) { [weak self] in
            guard let self else { return }
            guard !isShown else { return treesArrived() }
            isShown = true
            showTyped(diff, of: file)
        }
        // The letter does not wait for a slow parse; its colors follow.
        guard !isShown else { return }
        isShown = true
        showTyped(diff, of: file)
    }

    private func showTyped(_ diff: FileDiff, of file: ChangedFile) {
        closeChange()
        closeOpenChanges()
        if let previous = shownDiff { relocate(from: previous, to: diff) }
        shownDiff = diff
        showStructure(isTyping: true)
        showOpenChangesSoon()
        showHeader(file, hunks: diff.hunks)
    }

    private func present(_ diff: FileDiff, of file: ChangedFile) {
        waiting = nil
        closeChange()
        closeOpenChanges()
        codeView.hiddenChanges = []
        defer {
            showStructure()
            showPendingLine()
            showOpenChanges()
        }
        if file.id == shownPath, let previous = shownDiff {
            relocate(from: previous, to: diff)
        } else {
            let place = places[file.id]
            expandedRanges = place?.expandedRanges ?? []
            collapsed = place?.collapsed ?? []
            matchCollapsed()
            view.layoutSubtreeIfNeeded()
            codeView.show(diff, rows: self.rows(of: diff), mode: mode, hiding: collapsed)
            let rows = codeView.rows
            resetSelectionSide(for: diff)
            let firstChange = FileDiff.nextChange(in: rows, after: -1, deletions: codeView.deletions)
            if let place {
                // The file may have changed since.
                let row = rows.firstIndex(of: place.top) ?? rows.firstIndex(showing: place.top)
                    ?? rows.firstIndex(coveringNewLine: place.top.newLine ?? place.top.oldLine ?? 0)
                codeView.scrollToRow(row, offset: place.offset)
            } else {
                codeView.scrollToRow(max(0, (firstChange ?? 0) - Self.rowsAboveFirstChange))
            }
            codeView.moveCaret(toRow: place == nil ? firstChange ?? 0 : codeView.firstVisibleRow)
            if let caret = place?.caret { codeView.putCaret(on: caret.key, utf16Offset: caret.utf16Offset) }
            if let arrival = pendingArrival, arrival.path == file.id {
                let all = codeView.layout.all, deletions = codeView.allDeletions
                let start = arrival.change == .first ? FileDiff.nextChange(in: all, after: -1, deletions: deletions)
                    : FileDiff.previousChange(in: all, before: all.count + 1, deletions: deletions)
                if let start { reveal(shownRow(ofOrigin: start), force: true) }
            }
            findInNewFile()
        }
        pendingArrival = nil
        shownPath = file.id
        shownDiff = diff
    }

    /// For a view without a model that asks: `line` from 1, as soon as the file `id` is on screen.
    func showLine(_ line: Int, of id: String) {
        pendingLine = LineRequest(path: id, line: line)
        if waiting == nil { showPendingLine() }
    }

    /// Marks the line that was asked for and puts it in the middle. The mark stays until another file is chosen:
    /// it needs no timer, and it is still there after a look at the terminal.
    private func showPendingLine() {
        guard let request = pendingLine, request.path == shownPath, let diff = shownDiff else { return }
        pendingLine = nil
        guard let wanted = request.line else { return }
        let side: LineSide = diff.new.count == 0 ? .old : .new
        // The file may have become shorter since the search.
        let line = min(max(1, wanted), (side == .old ? diff.old : diff.new).count) - 1
        let key = CodeView.LineKey(side: side, line: line)
        let column = codeView.mode == .split ? side : nil
        if side == .new, codeView.row(showing: key, in: column) == nil { unfold(line: line) }
        codeView.markedLine = key
        if let side = column { codeView.selectionSide = side }
        if let row = codeView.row(showing: key, in: column) { codeView.moveCaret(toRow: row) }
        if let row = codeView.row(showing: key, in: column), request.showsWhole == true || !codeView.isInView(row) { codeView.center(row) }
        showFirstMatchInView()
        if let markedText { codeView.highlights = FindHighlights(found: makeIndex(diff).search(markedText, in: mode)) }
    }

    /// To the line itself, below those that stay above it.
    private func goToSticky(_ line: Int) {
        if codeView.row(showing: .init(side: .new, line: line), in: codeView.columns.last?.side) == nil { unfold(line: line) }
        guard let row = codeView.row(showing: .init(side: .new, line: line), in: codeView.columns.last?.side) else { return }
        if codeView.mode == .split { codeView.selectionSide = .new }
        codeView.scrollTo(y: max(0, codeView.top(ofRow: row) - codeView.gap(above: row) - codeView.coveredHeight(above: row)))
        codeView.moveCaret(toRow: row)
        focus()
    }

    /// Opens the fold that hides a line of the new version; what is at the top stays there.
    func unfold(line: Int) {
        guard let diff = codeView.diff else { return }
        keepOpen(line: line)
        let top = codeView.rows.indices.contains(codeView.firstVisibleRow) ? codeView.rows[codeView.firstVisibleRow] : nil
        let offset = codeView.firstVisibleOffset
        showExpanded(diff)
        if let index = top.flatMap(codeView.rows.firstIndex(of:)) { codeView.scrollToRow(index, offset: offset) }
    }

    private func keepOpen(line: Int) {
        collapsed.removeAll { $0.contains(line) }
        if !expandedRanges.contains(where: { $0.contains(line) }) { expandedRanges.append(line..<(line + 1)) }
    }

    func setFindBar(open: Bool) {
        findBar.isHidden = !open
        findBarHeight?.constant = open ? FindBar.height : 0
        view.layoutSubtreeIfNeeded()
    }

    /// Keeps the text that is at the top where it is, whatever changed above it.
    private func relocate(from previous: FileDiff, to diff: FileDiff) {
        let oldRows = codeView.rows
        let topRow = codeView.firstVisibleRow
        let offset = codeView.firstVisibleOffset
        func moved(_ range: Range<Int>) -> Range<Int> {
            let lower = previous.new.relocate(line: range.lowerBound, in: diff.new)
            let upper = previous.new.relocate(line: range.upperBound - 1, in: diff.new)
            return lower..<(max(lower, upper) + 1)
        }
        expandedRanges = expandedRanges.map(moved)
        // By the line above, which stays when the first line of the block is new.
        collapsed = collapsed.compactMap { range in
            previous.new.sameLine(as: range.lowerBound - 1, in: diff.new).map { ($0 + 1)..<max($0 + 2, moved(range).upperBound) }
        }
        matchCollapsed()
        let marked = markedRow(of: previous)
        let matchRow = currentMatchRow
        let oldMatch = find.currentMatch.flatMap(shownRow)
        let matchHeight = oldMatch.flatMap { codeView.visibleRowRange.contains($0) ? Double($0) - codeView.topRow : nil }
        if let match = find.currentMatch, match.side == .new {
            keepOpen(line: previous.new.relocate(line: match.line, in: diff.new))
        }
        if let key = codeView.markedLine {
            let (before, after) = key.side == .old ? (previous.old, diff.old) : (previous.new, diff.new)
            codeView.markedLine = after.count == 0 ? nil : CodeView.LineKey(side: key.side, line: before.relocate(line: key.line, in: after))
        }
        codeView.show(diff, rows: self.rows(of: diff), mode: mode, hiding: collapsed)
        let rows = codeView.rows
        let top = oldRows.indices.contains(topRow) ? diff.rowIndex(relocating: oldRows[topRow], from: previous, in: rows) : 0
        codeView.scrollToRow(top, offset: offset)
        mark(marked, of: previous)
        // Deleted or restored while open: the side that was clicked may have no text now, or be the old version.
        if (previous.new.count == 0) != (diff.new.count == 0) { resetSelectionSide(for: diff) }
        findAgain(after: previous, currentRow: matchRow)
        // A fold that has to open above the current match would push it out of view.
        if let matchHeight, let row = find.currentMatch.flatMap(shownRow), !codeView.visibleRowRange.contains(row) {
            codeView.scrollTo(y: codeView.y(ofRow: Double(row) - matchHeight))
        }
    }

    private func resetSelectionSide(for diff: FileDiff) {
        codeView.selectionSide = diff.new.count == 0 ? .old : .new
    }

    private func markedRow(of diff: FileDiff) -> DiffRow? {
        codeView.markedChange.flatMap { diff.changedRow(at: $0.lowerBound, in: codeView.rows) }
    }

    /// Puts the bar on the change on screen that holds `row`, a changed row of `previous`.
    private func mark(_ row: DiffRow?, of previous: FileDiff) {
        guard let row, let start = codeView.diff?.changeStart(relocating: row, from: previous, in: codeView.rows) else { return }
        codeView.markedChange = ChangeNavigation.block(in: codeView.rows, startingAt: start)
    }

    /// Shows the same diff in the current mode; needs neither git nor the parser.
    private func changeMode() {
        guard let diff = shownDiff else { return }
        closeChange()
        closeOpenChanges()
        let oldRows = codeView.rows
        let oldStart = codeView.markedChange?.lowerBound
        let visible = codeView.visibleRowRange
        let top = codeView.topRow
        let marked = markedRow(of: diff)
        let matchRow = currentMatchRow
        let oldMatch = find.currentMatch.flatMap(shownRow)
        if let match = find.currentMatch, match.side == .new { keepOpen(line: match.line) }
        codeView.show(diff, rows: self.rows(of: diff), mode: mode, hiding: collapsed)
        let rows = codeView.rows
        mark(marked, of: diff)
        findAgain(after: diff, currentRow: matchRow)

        // The current match or change is what is being read while it is in view; a fold above it may open to thousands of lines.
        var anchor: (old: Int, new: Int)?
        if let oldMatch, visible.contains(oldMatch) {
            anchor = find.currentMatch.flatMap(shownRow).map { (oldMatch, $0) }
        }
        if anchor == nil, let oldStart, visible.contains(oldStart) || oldStart == oldRows.count && visible.upperBound == oldStart {
            anchor = codeView.markedChange.map { (oldStart, $0.lowerBound) }
        }
        if anchor == nil {
            anchor = visible.lazy.compactMap { old in rows.firstIndex(showing: oldRows[old]).map { (old, $0) } }.first
        }
        if anchor == nil, !visible.isEmpty {
            anchor = (visible.lowerBound, diff.rowIndex(relocating: oldRows[visible.lowerBound], from: diff, in: rows))
        }
        if let anchor { codeView.scrollTo(y: codeView.y(ofRow: Double(anchor.new - anchor.old) + top)) }
    }

    private func expand(_ id: Int) {
        guard let diff = shownDiff else { return }
        for case .fold(id, let count) in codeView.rows { expandedRanges.append(id..<(id + count)) }
        showExpanded(diff)
    }

    func showExpanded(_ diff: FileDiff) {
        let marked = markedRow(of: diff)
        codeView.show(diff, rows: rows(of: diff), mode: mode, hiding: collapsed)
        mark(marked, of: diff)
    }

    // Escape closes the bar from the code too; the code view passes on the keys it does not use.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, isFindBarOpen { closeFind() } else { super.keyDown(with: event) }
    }

    func focus() {
        view.window?.makeFirstResponder(page?.textView ?? codeView)
    }

    /// Asks for the first or last change of `file` to be reached once its diff is on screen; forgotten if another file is chosen.
    func expectArrival(at change: Arrival, in file: ChangedFile) {
        pendingArrival = (file.path, change)
    }

    /// Moves to the next or previous change of the file on screen; false when there is none in that direction.
    func step(_ direction: ChangeNavigation.Direction) -> Bool {
        guard isShowingCode, !codeView.rows.isEmpty else { return false }
        // Changes in a collapsed block count too; it opens when its turn comes.
        let layout = codeView.layout, visible = codeView.visibleRowRange
        let shown = layout.origin(of: visible.lowerBound)..<(visible.isEmpty ? layout.origin(of: visible.lowerBound) : layout.origin(of: visible.upperBound - 1) + 1)
        guard let start = ChangeNavigation.target(in: layout.all, deletions: codeView.allDeletions, visited: codeView.markedChange.map { layout.origin(of: $0.lowerBound) },
                                                  visible: shown, direction: direction) else { return false }
        reveal(shownRow(ofOrigin: start), force: false)
        return true
    }

    private func reveal(_ start: Int, force: Bool) {
        let block = ChangeNavigation.block(in: codeView.rows, startingAt: start)
        codeView.markedChange = block
        if !codeView.hasSelection { codeView.moveCaret(toRow: block.lowerBound) }
        if let top = ChangeNavigation.scrollTop(forBlock: block, top: codeView.topRow, visibleRows: codeView.visibleRowCount, force: force) {
            codeView.scrollTo(y: codeView.y(ofRow: Double(top)))
        }
        // With open changes between them, rows say little about what is in view.
        if codeView.opensChanges, block.lowerBound < codeView.rows.count, !codeView.isInView(block.lowerBound) { codeView.center(block.lowerBound) }
        showWholeChange()
    }

    /// Opens every fold that touches a section the user expanded; fold ids move when hunks change, the sections' lines do not.
    private func rows(of diff: FileDiff) -> [DiffRow] {
        // Without changes there is nothing to fold around.
        if diff.hunks.isEmpty { return diff.rows(in: mode, expanded: nil) }
        var ids: Set<Int> = []
        var rows = diff.rows(in: mode, expanded: ids)
        while true {
            var grown = false
            for case .fold(let id, let count) in rows where expandedRanges.contains(where: { $0.overlaps(id..<(id + count)) }) {
                ids.insert(id)
                grown = true
            }
            if !grown { return rows }
            rows = diff.rows(in: mode, expanded: ids)
        }
    }
}
