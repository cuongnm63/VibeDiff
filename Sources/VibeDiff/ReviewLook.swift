import AppKit
import VibeDiffCore

/// Symbols and colors of pull requests.
enum ReviewLook {
    static func mark(_ service: ReviewService) -> NSImage {
        switch service {
        case .gitHub: gitHub
        case .gitLab: gitLab
        case .bitbucket: bitbucket
        }
    }

    // From Simple Icons; see LICENSES/simple-icons.txt. The space around them makes them as large as the one of GitHub looks.
    private static let gitLab = image("GitLab", "m23.6004 9.5927-.0337-.0862L20.3.9814a.851.851 0 0 0-.3362-.405.8748.8748 0 0 0-.9997.0539.8748.8748 0 0 0-.29.4399l-2.2055 6.748H7.5375l-2.2057-6.748a.8573.8573 0 0 0-.29-.4412.8748.8748 0 0 0-.9997-.0537.8585.8585 0 0 0-.3362.4049L.4332 9.5015l-.0325.0862a6.0657 6.0657 0 0 0 2.0119 7.0105l.0113.0087.03.0213 4.976 3.7264 2.462 1.8633 1.4995 1.1321a1.0085 1.0085 0 0 0 1.2197 0l1.4995-1.1321 2.4619-1.8633 5.006-3.7489.0125-.01a6.0682 6.0682 0 0 0 2.0094-7.003z", box: "-1 -1 26 26")
    private static let bitbucket = image("Bitbucket", "M.778 1.213a.768.768 0 00-.768.892l3.263 19.81c.084.5.515.868 1.022.873H19.95a.772.772 0 00.77-.646l3.27-20.03a.768.768 0 00-.768-.891zM14.52 15.53H9.522L8.17 8.466h7.561z", box: "-1.5 -1.5 27 27")

    // From Octicons; see LICENSES/octicons.txt.
    private static let gitHub = octicon("GitHub", "M8 0c4.42 0 8 3.58 8 8a8.013 8.013 0 0 1-5.45 7.59c-.4.08-.55-.17-.55-.38 0-.27.01-1.13.01-2.2 0-.75-.25-1.23-.54-1.48 1.78-.2 3.65-.88 3.65-3.95 0-.88-.31-1.59-.82-2.15.08-.2.36-1.02-.08-2.12 0 0-.67-.22-2.2.82-.64-.18-1.32-.27-2-.27-.68 0-1.36.09-2 .27-1.53-1.03-2.2-.82-2.2-.82-.44 1.1-.16 1.92-.08 2.12-.51.56-.82 1.28-.82 2.15 0 3.06 1.86 3.75 3.64 3.95-.23.2-.44.55-.51 1.07-.46.21-1.61.55-2.33-.66-.15-.24-.6-.83-1.23-.82-.67.01-.27.38.01.53.34.19.73.9.82 1.13.16.45.68 1.31 2.69.94 0 .67.01 1.3.01 1.49 0 .21-.15.45-.55.38A7.995 7.995 0 0 1 0 8c0-4.42 3.58-8 8-8Z")
    private static let pull = octicon("Pull request", "M1.5 3.25a2.25 2.25 0 1 1 3 2.122v5.256a2.251 2.251 0 1 1-1.5 0V5.372A2.25 2.25 0 0 1 1.5 3.25Zm5.677-.177L9.573.677A.25.25 0 0 1 10 .854V2.5h1A2.5 2.5 0 0 1 13.5 5v5.628a2.251 2.251 0 1 1-1.5 0V5a1 1 0 0 0-1-1h-1v1.646a.25.25 0 0 1-.427.177L7.177 3.427a.25.25 0 0 1 0-.354ZM3.75 2.5a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm0 9.5a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm8.25.75a.75.75 0 1 0 1.5 0 .75.75 0 0 0-1.5 0Z")
    private static let merge = octicon("Merged pull request", "M5.45 5.154A4.25 4.25 0 0 0 9.25 7.5h1.378a2.251 2.251 0 1 1 0 1.5H9.25A5.734 5.734 0 0 1 5 7.123v3.505a2.25 2.25 0 1 1-1.5 0V5.372a2.25 2.25 0 1 1 1.95-.218ZM4.25 13.5a.75.75 0 1 0 0-1.5.75.75 0 0 0 0 1.5Zm8.5-4.5a.75.75 0 1 0 0-1.5.75.75 0 0 0 0 1.5ZM5 3.25a.75.75 0 1 0 0 .005V3.25Z")

    private static func octicon(_ name: String, _ path: String) -> NSImage { image(name, path, box: "0 0 16 16") }

    private static func image(_ name: String, _ path: String, box: String) -> NSImage {
        let image = NSImage(data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\" viewBox=\"\(box)\"><path d=\"\(path)\"/></svg>".utf8)) ?? NSImage()
        image.isTemplate = true
        image.accessibilityDescription = name
        return image
    }

    static func color(_ state: PullRequest.State) -> NSColor {
        switch state {
        case .open: open
        case .draft: .secondaryLabelColor
        case .merged: merged
        case .closed: closed
        }
    }

    static func icon(_ state: PullRequest.State, size: CGFloat) -> NSImage {
        let shape = state == .merged ? merge : pull, color = color(state)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            shape.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    static let open = dynamic(light: 0x1A7F37, dark: 0x4CB782)
    static let merged = dynamic(light: 0x7A4FD0, dark: 0x8A7CF0)
    static let closed = dynamic(light: 0xCF222E, dark: 0xE5534B)
    static let running = dynamic(light: 0x9A6700, dark: 0xD9A53A)

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        func rgb(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }

    static func symbol(_ name: String, _ color: NSColor, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        // The sign inside a filled shape is white, the shape has the color.
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: name.hasSuffix("circle.fill") || name.hasSuffix("square.fill") ? [.white, color] : [color])))
    }

    /// `3h`, `5d`
    static func age(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        return switch seconds {
        case ..<60: "now"
        case ..<3600: "\(Int(seconds / 60))m"
        case ..<86_400: "\(Int(seconds / 3600))h"
        case ..<(86_400 * 30): "\(Int(seconds / 86_400))d"
        case ..<(86_400 * 365): "\(Int(seconds / 86_400 / 30))mo"
        default: "\(Int(seconds / 86_400 / 365))y"
        }
    }
}

/// A circle with the first letter of a name. The pictures are not loaded: the app itself connects to no server.
enum Avatar {
    private static let colors: [UInt32] = [0x5E6AD2, 0x26946B, 0xB5546E, 0xA8672B, 0x3F7FB5, 0x8C5AC0, 0x5B7F2A, 0xBF4F3F]

    static func draw(_ name: String, in rect: NSRect) {
        // Not `hashValue`, which is another one in every run.
        let value = colors[Int(name.utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) } % UInt32(colors.count))]
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1).setFill()
        NSBezierPath(ovalIn: rect).fill()
        let letter = NSAttributedString(string: name.prefix(1).uppercased(), attributes: [.font: NSFont.systemFont(ofSize: rect.height * 0.58, weight: .semibold), .foregroundColor: NSColor.white])
        let size = letter.size()
        letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    static func image(_ name: String, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { draw(name, in: $0); return true }
    }
}

extension PullRequest {
    struct Status: Equatable {
        let symbol: String
        let color: NSColor
        let text: String
    }

    /// What matters about it most.
    func status(in group: ReviewInbox.Group) -> Status {
        switch state {
        case .merged: return .init(symbol: "checkmark.circle.fill", color: ReviewLook.merged, text: mergedBy.map { "Merged by \($0)" } ?? "Merged")
        case .closed: return .init(symbol: "xmark.circle.fill", color: ReviewLook.closed, text: "Closed")
        case .open, .draft: break
        }
        if group == .reviewing {
            switch ownReview {
            case .approved: return .init(symbol: "checkmark.circle.fill", color: ReviewLook.open, text: "Approved by you")
            case .changesRequested: return .init(symbol: "exclamationmark.circle.fill", color: ReviewLook.closed, text: "You requested changes")
            default: return .init(symbol: "bubble.left", color: .secondaryLabelColor, text: "You commented")
            }
        }
        if state == .draft { return .init(symbol: "circle.dashed", color: .secondaryLabelColor, text: "Draft") }
        if checks == .failed { return .init(symbol: "xmark.circle.fill", color: ReviewLook.closed, text: "Checks failed") }
        if decision == .changesRequested { return .init(symbol: "exclamationmark.circle.fill", color: ReviewLook.closed, text: "Changes requested") }
        if checks == .running { return .init(symbol: "clock", color: ReviewLook.running, text: "Checks running") }
        if canMerge { return .init(symbol: "checkmark.circle.fill", color: ReviewLook.open, text: "Ready to merge") }
        if decision == .approved { return .init(symbol: "checkmark.circle.fill", color: ReviewLook.open, text: "Approved") }
        return .init(symbol: "circle", color: ReviewLook.running, text: group == .waiting ? "Waiting for you" : "Waiting for review")
    }

    var stateName: String {
        switch state {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }
}

/// What people write on GitHub has HTML in it, which the chat's markdown shows as it is written.
nonisolated enum ReviewText {
    private static let limit = 20_000

    static func render(_ source: String) -> NSAttributedString {
        let cut = source.count > limit ? source.prefix(limit) + "\n\n\u{2026}" : source[...]
        let text = NSMutableAttributedString(attributedString: ChatMarkdown.render(clean(String(cut)), streaming: false))
        while text.string.hasSuffix("\n") { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        return text
    }

    static func clean(_ source: String) -> String {
        var inCode = false
        let parts = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var runs: [(isCode: Bool, lines: [Substring])] = []
        for line in parts {
            let isFence = line.drop { $0 == " " }.hasPrefix("```")
            if runs.last?.isCode != (inCode || isFence) { runs.append((inCode || isFence, [])) }
            runs[runs.count - 1].lines.append(line)
            if isFence { inCode.toggle() }
        }
        return runs.map { run in
            let text = run.lines.joined(separator: "\n")
            return run.isCode ? text : withoutTags(text)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func withoutTags(_ text: String) -> String {
        text.replacing(/<!--(?s:.*?)-->/, with: "")
            .replacing(/(?i)<summary>(?s:(.*?))<\/summary>/) { "\n\n**\($0.1.trimmingCharacters(in: .whitespacesAndNewlines))**\n\n" }
            .replacing(/(?i)<img\b[^>]*?\balt="([^"]*)"[^>]*>/) { $0.1.isEmpty ? "" : "[\($0.1)]" }
            .replacing(/(?i)<br\s*\/?>/, with: "\n")
            .replacing(/(?i)<\/?(?:details|p|div|span|img|sub|sup|b|i|em|strong|h[1-6]|table|thead|tbody|tr|td|th|ul|ol|li|a|picture|source|kbd|center)\b[^>]*>/, with: "")
            .replacing(/(?m)^(\s*[-*+] )\[ \][ ]/) { "\($0.1)\u{2610} " }
            .replacing(/(?m)^(\s*[-*+] )\[[xX]\][ ]/) { "\($0.1)\u{2611} " }
    }
}

extension ReviewService {
    /// As a title.
    var requests: String { self == .gitLab ? "Merge Requests" : "Pull Requests" }
}
