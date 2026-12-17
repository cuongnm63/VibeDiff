import AppKit
import Testing
import VibeDiffCore
@testable import VibeDiff

@MainActor
struct ThemeTests {
    private func luminance(_ color: NSColor, _ name: NSAppearance.Name) -> Double {
        var result = 0.0
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            func linear(_ v: CGFloat) -> Double { v <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            result = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        }
        return result
    }

    private func contrast(_ a: NSColor, _ b: NSColor, _ name: NSAppearance.Name) -> Double {
        let (x, y) = (luminance(a, name), luminance(b, name))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func tokenColorsAreReadableOnPlainAddedAndRemovedRows(_ name: NSAppearance.Name) {
        for raw in 1...13 {
            let kind = TokenKind(rawValue: UInt8(raw))!
            guard let color = Theme.color(for: kind) else { continue }
            let required = kind == .comment ? 3.0 : 4.5
            for (label, background) in [("plain", Theme.background), ("added", Theme.addedRow), ("removed", Theme.removedRow)] {
                let ratio = contrast(color, background, name)
                #expect(ratio >= required, "\(kind) on \(label) \(name.rawValue): \(ratio)")
            }
        }
    }

    /// The stronger tint costs some contrast, so the marks have their own limits.
    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func textStaysReadableOnTheMarksWithinALine(_ name: NSAppearance.Name) {
        for (row, mark) in [(Theme.addedRow, Theme.addedInline), (Theme.removedRow, Theme.removedInline)] {
            #expect(contrast(Theme.text, mark, name) >= 4.5)
            for raw in 1...13 {
                let kind = TokenKind(rawValue: UInt8(raw))!
                guard let color = Theme.color(for: kind) else { continue }
                let ratio = contrast(color, mark, name)
                #expect(ratio >= 3, "\(kind) \(name.rawValue): \(ratio)")
            }
            let step = contrast(row, mark, name)
            #expect(step >= 1.25, "the mark does not stand out from its row in \(name.rawValue): \(step)")
        }
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func matchesStandOutAndTheirTextStaysReadable(_ name: NSAppearance.Name) {
        for (label, fill) in [("match", Theme.match), ("current", Theme.currentMatch), ("line", Theme.markedLine)] {
            #expect(contrast(Theme.text, fill, name) >= 4.5, "\(label) \(name.rawValue)")
            for raw in 1...13 {
                let kind = TokenKind(rawValue: UInt8(raw))!
                guard let color = Theme.color(for: kind) else { continue }
                let ratio = contrast(color, fill, name)
                #expect(ratio >= 3, "\(kind) on \(label) \(name.rawValue): \(ratio)")
            }
        }
        let below = [("plain", Theme.background), ("added", Theme.addedRow), ("removed", Theme.removedRow), ("added mark", Theme.addedInline),
                     ("removed mark", Theme.removedInline), ("selection", Theme.selection), ("inactive selection", Theme.inactiveSelection)]
        for (label, background) in below {
            for (edge, color) in [("match", Theme.matchEdge), ("current", Theme.currentMatchEdge)] {
                let ratio = contrast(color, background, name)
                #expect(ratio >= 3, "\(edge) edge on \(label) \(name.rawValue): \(ratio)")
            }
        }
        let step = contrast(Theme.matchEdge, Theme.currentMatchEdge, name)
        #expect(step >= 2, "the current match looks like the others in \(name.rawValue): \(step)")
    }

    @Test func plainKindsUseTheNormalTextColor() {
        #expect([TokenKind.variable, .operator, .punctuation].allSatisfy { Theme.color(for: $0) == nil })
    }
}
