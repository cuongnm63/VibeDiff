import AppKit
import VibeDiffCore

extension PlanUsage.Limit {
    var title: String {
        let name = switch kind {
        case "session": "5-hour limit"
        case "weekly_all": "7-day limit"
        default: group == "weekly" ? "7-day limit" : kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
        return scope.map { "\(name), \($0)" } ?? name
    }

    var color: NSColor {
        switch severity {
        case "normal": ChatTheme.link
        case "warning": .systemOrange
        default: ChatTheme.error
        }
    }

    /// "Resets at 15:40", with the day when that is not today.
    func resetText(now: Date) -> String {
        guard let resetsAt, resetsAt > now else { return "" }
        let isToday = Calendar.current.isDate(resetsAt, inSameDayAs: now)
        let time = resetsAt.formatted(date: .omitted, time: .shortened)
        return isToday ? "Resets at \(time)" : "Resets \(resetsAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))), \(time)"
    }
}

private func drawBar(_ frame: NSRect, _ limit: PlanUsage.Limit, at date: Date) {
    ChatTheme.inputBorder.setFill()
    NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2).fill()
    let percent = limit.percent(at: date)
    guard percent > 0 else { return }
    var used = frame
    // Never narrower than its round ends.
    used.size.width = max(frame.height, frame.width * percent / 100)
    limit.color.setFill()
    NSBezierPath(roundedRect: used, xRadius: frame.height / 2, yRadius: frame.height / 2).fill()
}

/// Two small bars, "5h" and "7d"; a click shows the numbers.
final class UsageButton: NSButton {
    private static let barWidth: CGFloat = 32
    private static let font = NSFont.systemFont(ofSize: 10.5)
    private(set) var limits: [(name: String, limit: PlanUsage.Limit)] = []
    private var attributes: [NSAttributedString.Key: Any] { [.font: Self.font, .foregroundColor: ChatTheme.secondaryText] }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        isHidden = true
        sendAction(on: .leftMouseDown)
        setAccessibilityLabel("Plan usage")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ usage: PlanUsage?) {
        limits = [("5h", usage?.fiveHours), ("7d", usage?.sevenDays)].compactMap { name, limit in limit.map { (name, $0) } }
        isHidden = limits.isEmpty
        let text = limits.map { "\($0.limit.title): \(Int($0.limit.percent(at: .now).rounded()))% used" }
        toolTip = text.joined(separator: "\n")
        setAccessibilityValue(text.joined(separator: ", "))
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func width(_ name: String) -> CGFloat { ceil((name as NSString).size(withAttributes: attributes).width) }

    override var intrinsicContentSize: NSSize {
        var total = CGFloat(max(0, limits.count - 1)) * 8
        for (name, _) in limits { total += width(name) + 4 + Self.barWidth }
        return NSSize(width: total, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for (name, limit) in limits {
            let size = (name as NSString).size(withAttributes: attributes)
            (name as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            x += width(name) + 4
            drawBar(NSRect(x: x, y: (bounds.height - 4) / 2, width: Self.barWidth, height: 4), limit, at: .now)
            x += Self.barWidth + 8
        }
    }
}

/// Every limit of the plan with its number and the time it begins again.
final class PlanUsageViewController: NSViewController {
    private final class Bar: NSView {
        let limit: PlanUsage.Limit
        init(_ limit: PlanUsage.Limit) {
            self.limit = limit
            super.init(frame: .zero)
            heightAnchor.constraint(equalToConstant: 6).isActive = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func draw(_ dirtyRect: NSRect) { drawBar(bounds, limit, at: .now) }
    }

    private static let width: CGFloat = 260
    private let stack = NSStackView()
    /// What it says, line by line.
    private(set) var lines: [String] = []

    override func loadView() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        view = stack
    }

    func show(_ status: AccountMonitor.Status, isAsking: Bool) {
        loadViewIfNeeded()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        lines = []
        let now = Date.now
        for limit in status.usage?.limits ?? [] {
            let title = label(limit.title, ChatTheme.smallBold, ChatTheme.text)
            let percent = label("\(Int(limit.percent(at: now).rounded()))%", ChatTheme.small, ChatTheme.text)
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            title.lineBreakMode = .byTruncatingTail
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [title, percent])
            row.distribution = .fill
            let bar = Bar(limit)
            for view in [row, bar] as [NSView] {
                stack.addArrangedSubview(view)
                view.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            }
            let reset = limit.resetText(now: now)
            if !reset.isEmpty { stack.addArrangedSubview(label(reset, ChatTheme.small, ChatTheme.secondaryText)) }
            stack.setCustomSpacing(12, after: stack.arrangedSubviews.last!)
        }
        let age = status.usageDate.map { now.timeIntervalSince($0) < 60 ? "Updated just now" : "Updated \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: now))" }
        stack.addArrangedSubview(label(isAsking ? "Updating\u{2026}" : age ?? "No answer from Claude Code", ChatTheme.small, ChatTheme.secondaryText))
        preferredContentSize = stack.fittingSize
    }

    private func label(_ text: String, _ font: NSFont, _ color: NSColor) -> NSTextField {
        lines.append(text)
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        return label
    }
}
