import AppKit
import Testing
import VibeDiffCore
@testable import VibeDiff

/// Renders the view and reads real pixels, so a color that never reaches the screen is caught.
@Suite(.serialized) @MainActor
struct CodeViewPixelTests {
    private func rgb(_ color: NSColor, _ appearance: NSAppearance) -> [CGFloat] {
        var result: [CGFloat] = []
        appearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            result = [c.redComponent, c.greenComponent, c.blueComponent]
        }
        return result
    }

    private func distance(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        zip(a, b).map { abs($0 - $1) }.max() ?? 0
    }

    /// The pixel in a region (view points) closest to `expected`, and how far the row background is from it.
    private func probe(_ rep: NSBitmapImageRep, scale: CGFloat, region: NSRect, expected: [CGFloat], background: [CGFloat]) -> (nearest: CGFloat, contrast: CGFloat) {
        var best = CGFloat.infinity
        for py in Int(region.minY * scale)..<Int(region.maxY * scale) {
            for px in Int(region.minX * scale)..<Int(region.maxX * scale) {
                guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
                best = min(best, distance([c.redComponent, c.greenComponent, c.blueComponent], expected))
            }
        }
        return (best, distance(expected, background))
    }

    private func render(_ fixture: CodeFixture, _ name: NSAppearance.Name) -> (NSBitmapImageRep, CGFloat, NSAppearance) {
        let appearance = NSAppearance(named: name)!
        fixture.window.appearance = appearance
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        let view = fixture.codeView
        let rep = view.bitmapImageRepForCachingDisplay(in: view.visibleRect)!
        view.cacheDisplay(in: view.visibleRect, to: rep)
        return (rep, CGFloat(rep.pixelsWide) / view.visibleRect.width, appearance)
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func textNumbersSignsAndFoldLabelUseTheThemeColors(_ name: NSAppearance.Name) {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.show(CodeFixture.sample(["let value = 1", "keep going"]))
        let view = fixture.codeView
        let (rep, scale, appearance) = render(fixture, name)
        let line = Theme.lineHeight
        let gutter = view.gutterWidth
        let signRegion = NSRect(x: gutter - view.charWidth - 14, y: 0, width: view.charWidth + 10, height: line)

        func check(_ label: String, row: Int, x0: CGFloat, x1: CGFloat, color: NSColor, background: NSColor) {
            let region = NSRect(x: x0, y: CGFloat(row) * line + 1, width: x1 - x0, height: line - 2)
            let result = probe(rep, scale: scale, region: region, expected: rgb(color, appearance), background: rgb(background, appearance))
            #expect(result.nearest < 0.12, "\(label) \(name.rawValue): nearest pixel is \(result.nearest) from the theme color")
            #expect(result.contrast > 0.25, "\(label) \(name.rawValue): theme color too close to its background")
        }
        check("code text", row: 0, x0: view.textOrigin, x1: view.textOrigin + 120, color: Theme.text, background: Theme.background)
        check("line number", row: 0, x0: 4, x1: gutter - view.charWidth - 16, color: Theme.gutterText, background: Theme.background)
        check("code text on removed row", row: 2, x0: view.textOrigin, x1: view.textOrigin + 40, color: Theme.text, background: Theme.removedRow)
        check("code text on added row", row: 3, x0: view.textOrigin, x1: view.textOrigin + 40, color: Theme.text, background: Theme.addedRow)
        check("minus sign", row: 2, x0: signRegion.minX, x1: signRegion.maxX, color: Theme.removedMark, background: Theme.removedRow)
        check("plus sign", row: 3, x0: signRegion.minX, x1: signRegion.maxX, color: Theme.addedMark, background: Theme.addedRow)
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func foldLabelUsesTheGutterColor(_ name: NSAppearance.Name) {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        fixture.codeView.scrollToRow(0)
        let (rep, scale, appearance) = render(fixture, name)
        let width = fixture.codeView.visibleRect.width
        let region = NSRect(x: fixture.codeView.gutterWidth + 20, y: 2, width: width - fixture.codeView.gutterWidth - 40, height: Theme.lineHeight - 4)
        let result = probe(rep, scale: scale, region: region, expected: rgb(Theme.gutterText, appearance), background: rgb(Theme.foldRow, appearance))
        #expect(result.nearest < 0.12, "fold label \(name.rawValue): nearest pixel is \(result.nearest) from the theme color")
        #expect(result.contrast > 0.12)
    }

    @Test func explicitRangeColorsStillWin() {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.codeView.colorSource = { _, lines in lines.map { _ in [ColoredRange(range: 0..<3, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))] } }
        fixture.show(CodeFixture.sample(["let value = 1", "keep going"]))
        let (rep, scale, _) = render(fixture, .darkAqua)
        let view = fixture.codeView
        let region = NSRect(x: view.textOrigin, y: 1, width: 3 * view.charWidth, height: Theme.lineHeight - 2)
        let result = probe(rep, scale: scale, region: region, expected: [1, 0, 0], background: [0, 0, 0])
        #expect(result.nearest < 0.2, "nearest \(result.nearest)")
    }

    @Test func cachedLinesFollowTheAppearanceOfTheView() {
        let fixture = CodeFixture(width: 900, height: 400)
        let dynamic = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1) : NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        }
        fixture.codeView.colorSource = { _, lines in lines.map { _ in [ColoredRange(range: 0..<3, color: dynamic)] } }
        fixture.show(CodeFixture.sample(["let value = 1", "keep going"]))
        fixture.window.appearance = NSAppearance(named: .darkAqua)
        // A line built outside draw (a click) must already use the view's appearance.
        _ = fixture.codeView.position(at: NSPoint(x: 300, y: 4))
        let view = fixture.codeView
        let region = NSRect(x: view.textOrigin, y: 1, width: 3 * view.charWidth, height: Theme.lineHeight - 2)
        let (darkRep, scale, _) = render(fixture, .darkAqua)
        #expect(probe(darkRep, scale: scale, region: region, expected: [1, 0, 0], background: [0, 0, 0]).nearest < 0.2)
        let (lightRep, lightScale, _) = render(fixture, .aqua)
        #expect(probe(lightRep, scale: lightScale, region: region, expected: [0, 0, 1], background: [1, 1, 1]).nearest < 0.2)
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func syntaxColorsReachTheScreenOnPlainAddedAndRemovedRows(_ name: NSAppearance.Name) async {
        let fixture = CodeFixture(width: 900, height: 400)
        let old = "let keep = 1\nconst gone = 1 // c\nlet end = 2\n"
        let new = "let keep = 1\nconst fresh = 'x' // c\nlet end = 2\n"
        fixture.show(FileDiff(old: TextLines(old), new: TextLines(new), hunks: [Hunk(old: 1..<2, new: 1..<2)]), path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        let (rep, scale, appearance) = render(fixture, name)
        let view = fixture.codeView
        // Rows: 0 keep, 1 removed, 2 added, 3 end. `const` is the first five columns.
        func keyword(row: Int, background: NSColor) {
            let region = NSRect(x: view.textOrigin, y: CGFloat(row) * Theme.lineHeight + 1, width: 5 * view.charWidth, height: Theme.lineHeight - 2)
            let result = probe(rep, scale: scale, region: region, expected: rgb(Theme.keyword, appearance), background: rgb(background, appearance))
            #expect(result.nearest < 0.12, "keyword row \(row) \(name.rawValue): \(result.nearest)")
        }
        keyword(row: 0, background: Theme.background)
        keyword(row: 1, background: Theme.removedRow)
        keyword(row: 2, background: Theme.addedRow)
        let comment = NSRect(x: view.textOrigin + 18 * view.charWidth, y: 2 * Theme.lineHeight + 1, width: 4 * view.charWidth, height: Theme.lineHeight - 2)
        let result = probe(rep, scale: scale, region: comment, expected: rgb(Theme.comment, appearance), background: rgb(Theme.addedRow, appearance))
        #expect(result.nearest < 0.12, "comment \(name.rawValue): \(result.nearest)")
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func plainTextAfterAColoredRunKeepsTheTextColor(_ name: NSAppearance.Name) {
        let fixture = CodeFixture(width: 900, height: 400)
        // The string is colored; everything after it is not, and must not inherit its color.
        fixture.codeView.colorSource = { _, lines in lines.map { _ in [ColoredRange(range: 0..<5, color: Theme.string)] } }
        fixture.show(CodeFixture.sample(["\"abc\" tail words here", "keep going"]))
        let (rep, scale, appearance) = render(fixture, name)
        let view = fixture.codeView
        let region = NSRect(x: view.textOrigin + 6 * view.charWidth, y: 1, width: 16 * view.charWidth, height: Theme.lineHeight - 2)
        let plain = probe(rep, scale: scale, region: region, expected: rgb(Theme.text, appearance), background: rgb(Theme.background, appearance))
        #expect(plain.nearest < 0.12, "text after a colored run \(name.rawValue): \(plain.nearest)")
    }
}
