import AppKit
import VibeDiffCore

/// Puts its views next to each other, in as many rows as they need, or below each other.
final class FlowView: NSView {
    private let gap: NSSize
    private(set) var items: [NSView] = []
    private var places: [(x: NSLayoutConstraint, y: NSLayoutConstraint, width: NSLayoutConstraint)] = []
    private var sizes: [NSSize] = []
    /// Each view in a row of its own.
    var isColumn = false { didSet { if isColumn != oldValue { place() } } }
    private var height: CGFloat = 0

    init(gap: NSSize) {
        self.gap = gap
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    func show(_ views: [NSView]) {
        items.forEach { $0.removeFromSuperview() }
        items = views
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        places = views.map { ($0.leadingAnchor.constraint(equalTo: leadingAnchor), $0.topAnchor.constraint(equalTo: topAnchor), $0.widthAnchor.constraint(equalToConstant: 0)) }
        sizes = views.map(\.fittingSize)
        NSLayoutConstraint.activate(places.flatMap { [$0.x, $0.y, $0.width] })
        place()
    }

    override func setFrameSize(_ size: NSSize) {
        let isNew = size.width != frame.width
        super.setFrameSize(size)
        if isNew { place() }
    }

    private func place() {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for (place, needed) in zip(places, sizes) {
            var size = needed
            if bounds.width > 0 { size.width = isColumn ? bounds.width : min(size.width, bounds.width) }
            if x > 0, isColumn || x + size.width > bounds.width {
                x = 0
                y += row + gap.height
                row = 0
            }
            (place.x.constant, place.y.constant, place.width.constant) = (x, y, size.width)
            x += size.width + gap.width
            row = max(row, size.height)
        }
        // A constraint that changes while the views are laid out would leave the old frame.
        guard height != y + row else { return }
        height = y + row
        invalidateIntrinsicContentSize()
    }
}

extension NSStackView {
    /// In place of what it has, each as wide as the stack.
    func show(_ views: [NSView]) {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        for view in views {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }
}

/// A short line at the side of a page: a picture, a text and what came of it.
final class SideRow: NSView {
    static let height: CGFloat = 28
    private let onClick: (() -> Void)?
    private var isHovered = false { didSet { needsDisplay = true } }

    init(image: NSImage?, text: NSAttributedString, trailing: NSImage? = nil, toolTip: String = "", onClick: (() -> Void)? = nil) {
        self.onClick = onClick
        super.init(frame: .zero)
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let picture = NSImageView(image: image ?? NSImage())
        let stack = NSStackView(views: [picture, label, trailing.map { NSImageView(image: $0) }].compactMap(\.self))
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(equalToConstant: 18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: OverviewLayout.rowInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
        self.toolTip = toolTip.isEmpty ? nil : toolTip
        setAccessibilityElement(true)
        setAccessibilityRole(onClick == nil ? .staticText : .button)
        setAccessibilityLabel([text.string, toolTip].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered, onClick != nil else { return }
        ChatTheme.bubble.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseEnteredAndExited, .activeInActiveApp])
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func resetCursorRects() { if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) } }
    override func mouseDown(with event: NSEvent) { if let onClick { onClick() } else { super.mouseDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

/// A round button that draws itself: the pages of a pull request, and the answers to it.
final class PillButton: QuietButton {
    /// Behind the title, such as a number.
    var detail = "" { didSet { if detail != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var isSelected = false { didSet { needsDisplay = true; setAccessibilityValue(isSelected) } }
    /// Filled with it while it can be clicked; the title is white then.
    var fill: NSColor?
    /// Behind an arrow at the end, for a choice of what the button does.
    var arrowMenu: (() -> NSMenu)? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private static let arrowWidth: CGFloat = 24
    private var arrowSpace: CGFloat { arrowMenu == nil ? 0 : Self.arrowWidth }
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let height: CGFloat = 28

    init(_ title: String, target: AnyObject? = nil, action: Selector? = nil) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        refusesFirstResponder = true
        setAccessibilityLabel(title)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(title) } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    private func text(_ color: NSColor, _ detailColor: NSColor) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: color])
        if !detail.isEmpty { text.append(NSAttributedString(string: "  \(detail)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular), .foregroundColor: detailColor])) }
        return text
    }

    override var intrinsicContentSize: NSSize { NSSize(width: ceil(text(.labelColor, .labelColor).size().width) + 26 + arrowSpace, height: Self.height) }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        let isFilled = fill != nil && isEnabled
        if let fill, isEnabled { fill.setFill() } else { (isSelected ? ChatTheme.bubble : ChatTheme.cardBackground).setFill() }
        shape.fill()
        if isEnabled, isHovered || isHighlighted {
            (isFilled ? NSColor.white : NSColor.labelColor).withAlphaComponent(isHighlighted ? 0.14 : 0.07).setFill()
            shape.fill()
        }
        if !isFilled {
            ChatTheme.cardBorder.withAlphaComponent(0.6).setStroke()
            shape.stroke()
        }
        let color: NSColor = !isEnabled ? .tertiaryLabelColor : isFilled ? .white : isSelected ? .labelColor : .secondaryLabelColor
        let text = text(color, .secondaryLabelColor), size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - arrowSpace - size.width) / 2 + (arrowMenu == nil ? 0 : 2), y: (bounds.height - size.height) / 2))
        guard arrowMenu != nil else { return }
        (isFilled ? NSColor.white.withAlphaComponent(0.35) : ChatTheme.cardBorder).setFill()
        NSRect(x: bounds.width - arrowSpace - 1, y: 6, width: 1, height: bounds.height - 12).fill()
        guard let arrow = Self.symbol("chevron.down", 9, color, weight: .semibold) else { return }
        arrow.draw(in: NSRect(x: bounds.width - arrowSpace / 2 - arrow.size.width / 2 - 2, y: (bounds.height - arrow.size.height) / 2, width: arrow.size.width, height: arrow.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let arrowMenu, isEnabled, convert(event.locationInWindow, from: nil).x > bounds.width - arrowSpace else { return super.mouseDown(with: event) }
        arrowMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
    }
}

/// The arrow in a circle that sends a comment.
final class SendCircle: QuietButton {
    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        setAccessibilityLabel("Comment")
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 28), heightAnchor.constraint(equalToConstant: 28)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        (isEnabled ? NSColor.labelColor.withAlphaComponent(isHovered || isHighlighted ? 0.8 : 1) : ChatTheme.bubble).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        guard let arrow = Self.symbol("arrow.up", 11, isEnabled ? Theme.background : .tertiaryLabelColor, weight: .bold) else { return }
        arrow.draw(in: NSRect(x: bounds.midX - arrow.size.width / 2, y: bounds.midY - arrow.size.height / 2, width: arrow.size.width, height: arrow.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// What it is about at the left and its facts at the right; where that leaves no room, the facts are in the middle.
final class OverviewLayout: NSView {
    private static let sideWidth: CGFloat = 260, gap: CGFloat = 48, margin: CGFloat = 32, widest: CGFloat = 1080
    private static let wideFrom: CGFloat = 800
    /// So much further to the left the rows at the side begin than what they show.
    static let rowInset: CGFloat = 6
    /// As wide as what it is about.
    let main: NSView
    private var wide: [NSLayoutConstraint] = [], narrow: [NSLayoutConstraint] = []
    private(set) var isWide: Bool?
    var onChange: (_ isWide: Bool) -> Void = { _ in }

    init(top: NSView, side: NSView, bottom: NSView) {
        main = top
        super.init(frame: .zero)
        let area = NSLayoutGuide()
        addLayoutGuide(area)
        for view in [top, side, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let full = area.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * Self.margin)
        // Below the holding priority of the panes beside it (260), which it would push together.
        full.priority = NSLayoutConstraint.Priority(255)
        NSLayoutConstraint.activate([
            full, area.centerXAnchor.constraint(equalTo: centerXAnchor), area.widthAnchor.constraint(lessThanOrEqualToConstant: Self.widest),
            top.topAnchor.constraint(equalTo: topAnchor, constant: 28), top.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            bottom.leadingAnchor.constraint(equalTo: area.leadingAnchor), side.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            bottom.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -28), side.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -28),
        ])
        let end = bottomAnchor.constraint(equalTo: topAnchor)
        end.priority = NSLayoutConstraint.Priority(1)
        end.isActive = true
        wide = [
            side.widthAnchor.constraint(equalToConstant: Self.sideWidth), side.topAnchor.constraint(equalTo: top.topAnchor, constant: 6),
            top.trailingAnchor.constraint(equalTo: side.leadingAnchor, constant: -Self.gap), bottom.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 26),
        ]
        narrow = [
            side.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: -Self.rowInset), side.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 20),
            top.trailingAnchor.constraint(equalTo: area.trailingAnchor), bottom.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: side.bottomAnchor, constant: 26),
        ]
        choose(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        choose(size.width >= Self.wideFrom)
    }

    private func choose(_ new: Bool) {
        guard new != isWide else { return }
        isWide = new
        NSLayoutConstraint.deactivate(new ? narrow : wide)
        NSLayoutConstraint.activate(new ? wide : narrow)
        onChange(new)
    }
}

/// Text that breaks at the width it gets.
final class TextBlock: NSTextField {
    init(_ text: NSAttributedString) {
        super.init(frame: .zero)
        isEditable = false
        isBordered = false
        drawsBackground = false
        isSelectable = true
        allowsEditingTextAttributes = true
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 0
        cell?.wraps = true
        cell?.isScrollable = false
        attributedStringValue = text
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard preferredMaxLayoutWidth != size.width else { return }
        preferredMaxLayoutWidth = size.width
        invalidateIntrinsicContentSize()
    }
}

/// A file with how much of it changed. A click opens its diff.
final class PullFileRow: NSView {
    let file: PullRequestFile
    private let onOpen: () -> Void
    private var isHovered = false { didSet { needsDisplay = true } }

    init(_ file: PullRequestFile, onOpen: @escaping () -> Void) {
        self.file = file
        self.onOpen = onOpen
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: SideRow.height).isActive = true
        toolTip = (file.file.oldPath.map { "\($0) \u{2192} \(file.file.path)" } ?? file.file.path) + (FileMark(file.file).map { "\n" + $0.meaning } ?? "")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(file.file.path), \(file.additions) added, \(file.deletions) removed")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) { onOpen() }
    override func accessibilityPerformPress() -> Bool { onOpen(); return true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        PointerArea.add(to: self, [.mouseEnteredAndExited, .activeInActiveApp])
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            ChatTheme.bubble.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let counts = PullRequestLook.counts(file.additions, file.deletions), width = counts.size().width
        counts.draw(at: NSPoint(x: bounds.maxX - 8 - width, y: bounds.midY - counts.size().height / 2))
        FileIcons.image(of: file.file.path).draw(in: NSRect(x: 6, y: bounds.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let path = file.file.path as NSString, folder = path.deletingLastPathComponent, style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let name = NSMutableAttributedString(string: path.lastPathComponent, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
        if !folder.isEmpty { name.append(NSAttributedString(string: "  \(folder)/", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])) }
        name.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: name.length))
        name.draw(with: NSRect(x: 30, y: bounds.midY - name.size().height / 2, width: max(0, bounds.width - 30 - 16 - width), height: name.size().height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

enum PullRequestLook {
    static func text(_ string: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    /// A label that is cut when it gets narrow; one made with `labelWithAttributedString` alone would break between letters.
    static func line(_ text: NSAttributedString) -> NSTextField {
        let text = NSMutableAttributedString(attributedString: text), style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        let label = NSTextField(labelWithAttributedString: text)
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        return label
    }

    static func counts(_ additions: Int, _ deletions: Int) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let text = NSMutableAttributedString()
        if additions > 0 || deletions == 0 { text.append(NSAttributedString(string: "+\(additions)", attributes: [.font: font, .foregroundColor: Theme.addedMark])) }
        if deletions > 0 { text.append(NSAttributedString(string: (additions > 0 ? "  " : "") + "\u{2212}\(deletions)", attributes: [.font: font, .foregroundColor: Theme.removedMark])) }
        return text
    }

    /// Something at the side of a page, with its rows.
    static func fact(_ title: String, _ rows: [NSView]) -> NSView {
        let caption = heading(title, inset: OverviewLayout.rowInset)
        let stack = NSStackView(views: [caption] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.setCustomSpacing(6, after: caption)
        for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    static func heading(_ text: String, inset: CGFloat = 0) -> NSView { Self.inset(Self.text(text, color: .secondaryLabelColor), by: inset) }

    static func inset(_ text: NSAttributedString, by inset: CGFloat = OverviewLayout.rowInset) -> NSView {
        let title = NSMutableAttributedString(attributedString: text), style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = inset
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))
        let label = NSTextField(labelWithAttributedString: title)
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return label
    }

    static func code(_ string: String, size: CGFloat = 13, color: NSColor = .secondaryLabelColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: ChatTheme.code(size), .foregroundColor: color])
    }

    static func checks(_ checks: [PullRequestCheck]) -> (symbol: String, color: NSColor, text: String) {
        let failed = checks.count { $0.state == .failed }, running = checks.count { $0.state == .running }, passed = checks.count { $0.state == .passed }
        if failed > 0 { return ("xmark.circle.fill", ReviewLook.closed, "\(failed) \(failed == 1 ? "check" : "checks") failed") }
        if running > 0 { return ("clock", ReviewLook.running, "\(running) \(running == 1 ? "check" : "checks") running") }
        return ("checkmark.circle.fill", ReviewLook.open, "\(passed) \(passed == 1 ? "check" : "checks") passed")
    }

    /// How many of them are through, and how they ended.
    static func bar(_ checks: [PullRequestCheck]) -> NSImage {
        let parts: [(CheckState, NSColor)] = [(.passed, ReviewLook.open), (.failed, ReviewLook.closed), (.running, ReviewLook.running)]
        let counts = parts.map { part in CGFloat(checks.count { $0.state == part.0 }) }, all = max(1, counts.reduce(0, +))
        return NSImage(size: NSSize(width: 56, height: 14), flipped: false) { rect in
            var x: CGFloat = 0
            NSBezierPath(roundedRect: NSRect(x: 0, y: 5.5, width: rect.width, height: 3), xRadius: 1.5, yRadius: 1.5).addClip()
            for (count, part) in zip(counts, parts) where count > 0 {
                part.1.setFill()
                NSRect(x: x, y: 5.5, width: rect.width * count / all, height: 3).fill()
                x += rect.width * count / all
            }
            return true
        }
    }

    static func symbol(_ state: CheckState) -> (String, NSColor) {
        switch state {
        case .passed: ("checkmark.circle.fill", ReviewLook.open)
        case .failed: ("xmark.circle.fill", ReviewLook.closed)
        case .running: ("clock", ReviewLook.running)
        case .skipped: ("minus.circle", .secondaryLabelColor)
        }
    }

    static func symbol(_ state: ReviewState?) -> NSImage? {
        switch state {
        case .approved: ReviewLook.symbol("checkmark.circle.fill", ReviewLook.open, size: 13)
        case .changesRequested: ReviewLook.symbol("exclamationmark.circle.fill", ReviewLook.closed, size: 13)
        case .commented: ReviewLook.symbol("bubble.left", .secondaryLabelColor, size: 12)
        default: nil
        }
    }
}

/// What the user says, in one box with the three ways to send it.
final class ReviewComposer: NSView {
    let textView = CommitTextView(usingTextLayoutManager: true)
    let commentButton: NSButton = SendCircle()
    let changesButton: NSButton = PillButton("Request Changes")
    let approveButton: NSButton = PillButton("Approve")
    private let avatar = NSImageView()
    /// Who writes.
    var viewer = "" { didSet { if viewer != oldValue { avatar.image = Avatar.image(viewer, size: 18) } } }
    let hintLabel = NSTextField(labelWithString: "")
    var onSend: (ReviewAnswer) -> Void = { _ in }
    var onTextChange: (String) -> Void = { _ in }
    private var canReview = false, canComment = false, isApproved = false
    var isSending = false { didSet { enable() } }

    var text: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init() {
        super.init(frame: .zero)
        textView.placeholder = "Leave a comment\u{2026}"
        textView.setUpPlainText(font: ChatTheme.body, color: ChatTheme.text)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.setAccessibilityLabel("Comment on the pull request")
        textView.onCommit = { [weak self] in if let self, commentButton.isEnabled { onSend(.comment) } else { NSSound.beep() } }
        textView.onTextChange = { [weak self] in
            guard let self else { return }
            enable()
            onTextChange(textView.string)
        }
        for (button, action) in [(commentButton, #selector(comment(_:))), (changesButton, #selector(requestChanges(_:))), (approveButton, #selector(approve(_:)))] {
            button.target = self
            button.action = action
        }
        (approveButton as? PillButton)?.fill = NSColor(srgbRed: 0.12, green: 0.52, blue: 0.25, alpha: 1)
        commentButton.toolTip = "Send the comment (\u{2318}\u{21A9})"
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let box = InputBox()
        box.wantsLayer = true
        box.cornerRadius = 10
        let buttons = NSStackView(views: [hintLabel, changesButton, approveButton, commentButton])
        buttons.spacing = 8
        hintLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        for view in [avatar, scroll, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            avatar.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            avatar.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            avatar.widthAnchor.constraint(equalToConstant: 18), avatar.heightAnchor.constraint(equalToConstant: 18),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 5),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            scroll.heightAnchor.constraint(equalToConstant: 38),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 5),
            buttons.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            buttons.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
        ])
        show(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ pull: PullRequestDetails?) {
        let isOpen = pull.map { $0.summary.state == .open || $0.summary.state == .draft } ?? false
        canComment = pull != nil
        canReview = isOpen && pull?.isOwn == false
        isApproved = isOpen && pull?.isApprovedByViewer == true
        hintLabel.stringValue = pull == nil ? "" : !isOpen ? "It is not open any more." : pull?.isOwn == true ? "You cannot review your own \(pull?.id.service.request ?? "pull request")." : ""
        approveButton.title = isApproved ? "Approved" : "Approve"
        enable()
    }

    private func enable() {
        let hasText = !text.isEmpty
        commentButton.isEnabled = canComment && hasText && !isSending
        // GitHub refuses it without a reason.
        changesButton.isEnabled = canReview && hasText && !isSending
        changesButton.toolTip = hasText ? nil : "Write what should change first"
        approveButton.isEnabled = canReview && !isSending && !isApproved
        textView.isEditable = canComment && !isSending
    }

    /// Empties what was sent, unless something else was typed since.
    func clear(_ sent: String) {
        guard text == sent else { return }
        textView.string = ""
        textView.didChangeText()
    }

    @objc private func comment(_ sender: Any?) { onSend(.comment) }
    @objc private func requestChanges(_ sender: Any?) { onSend(.requestChanges) }
    @objc private func approve(_ sender: Any?) { onSend(.approve) }
}

final class InputBox: NSView {
    var cornerRadius: CGFloat = 10
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        layer?.backgroundColor = ChatTheme.inputBackground.cgColor
        layer?.borderColor = ChatTheme.inputBorder.cgColor
    }
}
