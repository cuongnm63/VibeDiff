import AppKit
import VibeDiffCore

/// Symbols and colors of issues.
enum IssueLook {
    /// `#5e6ad2`
    static func color(_ hex: String) -> NSColor {
        guard hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return .secondaryLabelColor }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func icon(_ state: LinearState, size: CGFloat = 14) -> NSImage? {
        // Linear's own colors for what waits are too light for a white window.
        let (symbol, color): (String, NSColor) = switch state.kind {
        case .backlog: ("circle.dotted", .secondaryLabelColor)
        case .unstarted: ("circle", .secondaryLabelColor)
        case .triage: ("arrow.left.arrow.right.circle.fill", self.color(state.color))
        case .started: ("circle.lefthalf.filled", self.color(state.color))
        case .completed: ("checkmark.circle.fill", self.color(state.color))
        case .canceled, .duplicate: ("xmark.circle.fill", .tertiaryLabelColor)
        }
        return ReviewLook.symbol(symbol, color, size: size)
    }

    /// Three bars, as many of them dark as it is high.
    static func priority(_ value: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            if value == 1 {
                ReviewLook.symbol("exclamationmark.square.fill", IssueLook.color("#f2790f"), size: 13)?.draw(in: rect)
                return true
            }
            for bar in 0..<3 {
                NSColor.secondaryLabelColor.withAlphaComponent(value > 0 && bar < 5 - value ? 1 : 0.3).setFill()
                NSBezierPath(roundedRect: NSRect(x: 1 + CGFloat(bar) * 4.5, y: 2, width: 3, height: value == 0 ? 2 : 4 + CGFloat(bar) * 3), xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        return image
    }

    static func dot(_ label: LinearLabel) -> NSImage {
        let color = color(label.color)
        return NSImage(size: NSSize(width: 9, height: 9), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }

    /// Pictures need the login, so they are links to Linear.
    static func text(_ markdown: String) -> NSAttributedString { ReviewText.render(readable(markdown)) }

    /// Without the marks of sections that close, which only Linear has. In code they are lines of a diff.
    static func readable(_ markdown: String) -> String {
        var inCode = false
        return markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line in
            if line.drop(while: { $0 == " " }).hasPrefix("```") { inCode.toggle() }
            guard !inCode else { return String(line) }
            if let title = line.wholeMatch(of: /\+\+\+ +(\S.*)/) { return "**\(title.1)**\n" }
            return line.wholeMatch(of: /\+\+\+ */) != nil ? "" : String(line).replacing(/!\[([^\]]*)\]\(([^)\s]+)[^)]*\)/) { "[\($0.1.isEmpty ? "Picture" : $0.1)](\($0.2))" }
        }.joined(separator: "\n")
    }

    /// `2026-12-31` as people here write it.
    static func day(_ text: String) -> String {
        guard let date = try? Date(text, strategy: .iso8601.year().month().day()) else { return text }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = .gmt
        return date.formatted(style)
    }
}
