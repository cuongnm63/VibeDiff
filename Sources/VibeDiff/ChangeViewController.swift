import AppKit
import VibeDiffCore

/// Right below a change, and gone with a click elsewhere, Escape or scrolling.
final class ChangePanel: NSPanel {
    private static let gap: CGFloat = 3
    private var isClosing = false
    var onClose: () -> Void = {}

    override var canBecomeKey: Bool { true }

    init(_ content: ChangeViewController) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        contentViewController = content
        setContentSize(content.preferredContentSize)
    }

    /// `lines`: on the screen. Above them if there is no room below.
    func open(beside lines: NSRect, of parent: NSWindow) {
        appearance = parent.appearance
        let below = lines.minY - Self.gap - frame.height, least = parent.screen?.visibleFrame.minY ?? 0
        setFrameOrigin(NSPoint(x: lines.minX, y: below >= least ? below : lines.maxY + Self.gap))
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
    }

    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { close() } else { super.keyDown(with: event) } }
    override func cancelOperation(_ sender: Any?) { close() }
    override func performClose(_ sender: Any?) { close() }

    override func resignKey() {
        super.resignKey()
        close(returningKey: false)
    }

    override func close() { close(returningKey: true) }

    private func close(returningKey: Bool) {
        guard !isClosing, let parent else { return }
        isClosing = true
        parent.removeChildWindow(self)
        super.close()
        if returningKey { parent.makeKey() }
        onClose()
        isClosing = false
    }
}

private final class ChangeBox: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = Theme.plainTabEdge.cgColor
        layer?.backgroundColor = Theme.frame.cgColor
    }
}

/// Leaves scrolling to the code around it when all its lines are visible.
private final class ChangeScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let fits = (documentView?.frame.height ?? 0) <= contentView.bounds.height + 1
        if fits, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}

/// One change of the file on screen: what the lines were, and what they are now.
final class ChangeViewController: NSViewController {
    private static let mostRows = 16, headerHeight: CGFloat = 34
    let titleLabel = NSTextField(labelWithString: ""), countLabel = NSTextField(labelWithString: "")
    let previousButton = IconButton("chevron.up", "Previous Change", size: 24), nextButton = IconButton("chevron.down", "Next Change", size: 24)
    let copyButton = IconButton("doc.on.doc", "Copy the Old Lines", size: 24), diffButton = IconButton("rectangle.split.1x2", "Show All Changes in One Column", size: 24)
    let hideButton = IconButton("xmark", "Hide This Change", size: 24)
    /// nil for new lines, which stand in the file itself.
    let codeView: CodeView?
    private let old: String
    private let width: CGFloat
    var onStep: (Int) -> Void = { _ in }
    var onShowDiff: () -> Void = {}
    /// Only where it opens without a click; elsewhere a click beside it closes it.
    var onHide: (() -> Void)?

    /// `place`: among the changes that can be stepped to.
    init(_ diff: FileDiff, hunk: Hunk, place: (index: Int, count: Int), width: CGFloat, colors: ((LineSide, Range<Int>) -> [[ColoredRange]])?) {
        self.width = width
        old = hunk.old.map { String(diff.old[$0]) }.joined(separator: "\n")
        codeView = hunk.old.isEmpty ? nil : CodeView(frame: .zero)
        super.init(nibName: nil, bundle: nil)
        titleLabel.stringValue = Self.title(hunk)
        countLabel.stringValue = "\(place.index + 1) of \(place.count)"
        previousButton.isEnabled = place.index > 0
        nextButton.isEnabled = place.index < place.count - 1
        copyButton.isHidden = hunk.old.isEmpty
        codeView?.colorSource = colors
        codeView?.show(diff, rows: hunk.old.map { .removed(old: $0) } + hunk.new.map { .added(new: $0) })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func title(_ hunk: Hunk) -> String {
        func lines(_ range: Range<Int>) -> String { range.count == 1 ? "line \(range.lowerBound + 1)" : "lines \(range.lowerBound + 1)\u{2013}\(range.upperBound)" }
        if hunk.old.isEmpty { return "Added \(lines(hunk.new))" }
        if !hunk.new.isEmpty { return "Changed \(lines(hunk.new))" }
        let count = hunk.old.count == 1 ? "1 line" : "\(hunk.old.count) lines"
        return hunk.new.lowerBound == 0 ? "Removed \(count) at the top" : "Removed \(count) after line \(hunk.new.lowerBound)"
    }

    static func height(of hunk: Hunk, lineHeight: CGFloat) -> CGFloat {
        headerHeight + (hunk.old.isEmpty ? 0 : CGFloat(min(hunk.old.count + hunk.new.count, mostRows)) * lineHeight + 6)
    }

    override func loadView() {
        let root = ChangeBox()
        hideButton.isHidden = onHide == nil
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        for (button, action) in [(previousButton, #selector(previous(_:))), (nextButton, #selector(next(_:))), (copyButton, #selector(copyOld(_:))), (diffButton, #selector(showDiff(_:))), (hideButton, #selector(hide(_:)))] {
            button.target = self
            button.action = action
        }
        let header = NSStackView(views: [titleLabel, countLabel, NSView(), previousButton, nextButton, copyButton, diffButton, hideButton])
        header.spacing = 6
        header.setCustomSpacing(10, after: titleLabel)
        header.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor), header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
        ])
        var height = Self.headerHeight
        if let codeView {
            let scroll = ChangeScrollView(), text = CGFloat(min(codeView.rows.count, Self.mostRows)) * codeView.lineHeight
            scroll.documentView = codeView
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor), scroll.heightAnchor.constraint(equalToConstant: text),
                scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
            height += text + 6
        }
        root.setFrameSize(NSSize(width: width, height: height))
        preferredContentSize = NSSize(width: width, height: height)
        view = root
    }

    @objc private func previous(_ sender: Any?) { onStep(-1) }
    @objc private func next(_ sender: Any?) { onStep(1) }
    @objc private func showDiff(_ sender: Any?) { onShowDiff() }
    @objc private func hide(_ sender: Any?) { onHide?() }
    @objc private func copyOld(_ sender: Any?) { ProjectWindowController.copy(old) }
}

extension CodeViewController {
    /// Shows one of the diff's hunks beside its mark.
    func openChange(_ index: Int) {
        let marks = codeView.changeMarks
        guard let diff = codeView.diff, let place = marks.firstIndex(where: { $0.index == index }), diff.hunks.indices.contains(index) else { return }
        if codeView.opensChanges, marks[place].kind != .added { return goToOpenChange(index) }
        closeChange()
        goToChange(index)
        let area = codeView.area(of: marks[place]), visible = codeView.visibleRect, room = visible.maxX - area.maxX - 24
        let width = min(760, max(360, room))
        let content = ChangeViewController(diff, hunk: diff.hunks[index], place: (place, marks.count), width: width, colors: codeView.colorSource)
        content.onStep = { [weak self] step in
            if let self, codeView.changeMarks.indices.contains(place + step) { openChange(codeView.changeMarks[place + step].index) }
        }
        content.onShowDiff = { [weak self] in self?.showAllChanges() }
        guard let window = codeView.window else { return }
        let panel = ChangePanel(content)
        panel.onClose = { [weak self, weak panel] in if self?.changePanel === panel { self?.changePanel = nil } }
        changePanel = panel
        changeOrigin = visible.origin
        // It begins where the text does, and covers no part of a line: a wedge stands between two.
        let isWedge = marks[place].rows.isEmpty, top = max(visible.minY, isWedge ? area.midY : area.minY), bottom = min(visible.maxY, isWedge ? area.midY : area.maxY)
        let lines = CGRect(x: codeView.columns.last?.textMinX ?? area.maxX, y: top, width: width, height: max(0, bottom - top))
        panel.open(beside: window.convertToScreen(codeView.convert(lines, to: nil)), of: window)
    }

    func closeChange() { changePanel?.close() }

    func showAllChanges() {
        closeChange()
        if let onChooseMode { onChooseMode(.unified) } else { mode = .unified }
        focus()
    }

    /// It would no longer stand at its lines.
    func codeScrolled() {
        if changePanel != nil, codeView.visibleRect.origin != changeOrigin { closeChange() }
        placeOpenChanges()
        showOpenChangesSoon()
    }

    /// Into view, as the change that the next step goes on from.
    func goToChange(_ index: Int, centers: Bool = false) {
        guard let mark = codeView.changeMarks.first(where: { $0.index == index }), !codeView.rows.isEmpty else { return }
        let row = min(mark.rows.lowerBound, codeView.rows.count - 1)
        codeView.markedChange = mark.rows
        if !codeView.hasSelection { codeView.moveCaret(toRow: row) }
        if centers || !codeView.isInView(row) { codeView.center(row) }
    }
}
