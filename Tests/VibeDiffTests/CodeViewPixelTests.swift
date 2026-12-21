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

    /// One bitmap as large as the pane costs about 17 MB on a Retina display.
    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func nothingBehindTheCodeHasABitmapOfThePanesSize(_ name: NSAppearance.Name) async throws {
        let fixture = CodeFixture(width: 900, height: 400)
        let appearance = NSAppearance(named: name)!
        fixture.window.appearance = appearance
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        func bitmaps(_ layer: CALayer?) -> [CALayer] {
            guard let layer, layer !== fixture.controller.scrollView.layer else { return [] }
            return (layer.contents == nil ? [] : [layer]) + (layer.sublayers ?? []).flatMap(bitmaps)
        }
        let pane = fixture.controller.view
        #expect(await waitUntil { !bitmaps(pane.layer).isEmpty })
        await pump(0.2)
        let sizes = bitmaps(pane.layer).map(\.bounds.size)
        #expect(sizes.allSatisfy { $0.height <= CodeViewController.headerHeight || $0.width <= ChangeRuler.width }, "\(sizes)")
        let color = try #require(pane.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)))
        #expect(distance(rgb(color, appearance), rgb(Theme.background, appearance)) < 0.01)
    }

    @Test func theBackgroundFollowsALiveSwitchBetweenLightAndDark() async throws {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        let pane = fixture.controller.view
        for name in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
            let appearance = NSAppearance(named: name)!
            fixture.window.appearance = appearance
            let wanted = rgb(Theme.background, appearance)
            #expect(await waitUntil(3) {
                pane.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)).map { distance(rgb($0, appearance), wanted) < 0.01 } ?? false
            }, "\(name.rawValue)")
        }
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
        // On a busy machine the rows come first and their colors later.
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty && fixture.codeView.colorSource?(.new, 0..<1).first?.isEmpty == false })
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

    /// Renders in sRGB instead of the color space of the display, so flat colors can be compared exactly.
    private func renderExact(_ fixture: CodeFixture, _ name: NSAppearance.Name) -> (NSBitmapImageRep, CGFloat, NSAppearance) {
        fixture.window.appearance = NSAppearance(named: name)!
        let view = fixture.codeView
        let visible = view.visibleRect
        let context = CGContext(data: nil, width: Int(visible.width) * 2, height: Int(visible.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: visible.height * 2)
        context.scaleBy(x: 2, y: -2)
        context.translateBy(x: -visible.minX, y: -visible.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance { view.draw(visible) }
        NSGraphicsContext.restoreGraphicsState()
        return (NSBitmapImageRep(cgImage: context.makeImage()!), 2, NSAppearance(named: name)!)
    }

    private func pixel(_ rep: NSBitmapImageRep, _ scale: CGFloat, x: CGFloat, y: CGFloat) -> [CGFloat] {
        // The raw bytes: `colorAt` takes them for colors of the display.
        var samples = [Int](repeating: 0, count: 4)
        rep.getPixel(&samples, atX: Int(x * scale), y: Int(y * scale))
        return samples.prefix(3).map { CGFloat($0) / 255 }
    }

    private func isColor(_ pixel: [CGFloat], _ color: NSColor, _ appearance: NSAppearance) -> Bool {
        distance(pixel, rgb(color, appearance)) < 0.02
    }

    private func longAndShort(_ mode: DiffMode) -> CodeFixture {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.controller.mode = mode
        let long = String(repeating: "M", count: 200)
        // Rows in split mode: 0 context, 1 long old line next to a filler, 2 context.
        fixture.show(FileDiff(old: TextLines("a\n\(long)\nb\n"), new: TextLines("a\nb\n"), hunks: [Hunk(old: 1..<2, new: 1..<1)]))
        return fixture
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func aLongLineNeverDrawsOverTheOtherHalf(_ name: NSAppearance.Name) {
        let fixture = longAndShort(.split)
        let view = fixture.codeView
        for scroll in [CGFloat(0), 300] {
            view.scrollTo(x: scroll, y: 0)
            let (rep, scale, appearance) = renderExact(fixture, name)
            let left = view.visibleRect.minX
            #expect(left == scroll)
            let right = view.columns[1].minX - left
            let y = 1.5 * Theme.lineHeight
            for x in stride(from: right + 2, to: view.visibleRect.width - 2, by: 1) where abs(x - (right + view.gutterWidth)) > 2 {
                let seen = pixel(rep, scale, x: x, y: y)
                #expect(isColor(seen, Theme.fillerRow, appearance), "x \(x) scroll \(scroll): \(seen)")
            }
            // The gutter of the left half covers text that scrolled under it, and the halves have a line between them.
            #expect(isColor(pixel(rep, scale, x: 4, y: y), Theme.removedRow, appearance))
            #expect(isColor(pixel(rep, scale, x: right - 0.5, y: y), Theme.separator, appearance))
        }
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func theWholeFileHasMarksBesideWhatChanged(_ name: NSAppearance.Name) {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.controller.mode = .full
        fixture.show(FileDiff(old: TextLines("a\nb\ngone\nd\n"), new: TextLines("a\nB\nd\nnew\n"), hunks: [Hunk(old: 1..<2, new: 1..<2), Hunk(old: 2..<3, new: 2..<2), Hunk(old: 4..<4, new: 3..<4)]))
        let view = fixture.codeView, (rep, scale, appearance) = renderExact(fixture, name), line = Theme.lineHeight
        #expect(view.changeMarks.map(\.kind) == [.changed, .removed, .added] && view.changeMarks.map(\.rows) == [1..<2, 2..<2, 3..<4])
        let bar = view.gutterWidth - 2
        #expect(isColor(pixel(rep, scale, x: bar, y: 1.4 * line), Theme.changedBar, appearance))
        #expect(isColor(pixel(rep, scale, x: bar - 3, y: 2 * line), Theme.removedMark, appearance))
        #expect(isColor(pixel(rep, scale, x: bar, y: 3.5 * line), Theme.addedBar, appearance))
        // The text itself is as it is.
        #expect(isColor(pixel(rep, scale, x: 600, y: 1.5 * line), Theme.background, appearance) && isColor(pixel(rep, scale, x: bar, y: 0.5 * line), Theme.background, appearance))
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua], DiffMode.allCases)
    func theDifferingPartOfALineHasAStrongerTint(_ name: NSAppearance.Name, _ mode: DiffMode) {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.controller.mode = mode
        fixture.show(FileDiff(old: TextLines("a\nif (a) {\n"), new: TextLines("a\nif (a && b) {\n"), hunks: [Hunk(old: 1..<2, new: 1..<2)]))
        let view = fixture.codeView
        let (rep, scale, appearance) = renderExact(fixture, name)
        let row = mode == .unified ? 2 : 1
        let origin = view.columns.last!.textOrigin
        // The top edge of a row has no glyphs.
        let y = CGFloat(row) * Theme.lineHeight + 1
        let behind = mode == .full ? Theme.background : Theme.addedRow
        #expect(isColor(pixel(rep, scale, x: origin + 7 * view.charWidth, y: y), mode == .full ? Theme.background : Theme.addedInline, appearance))
        #expect(isColor(pixel(rep, scale, x: origin + 2 * view.charWidth, y: y), behind, appearance))
        #expect(isColor(pixel(rep, scale, x: origin + 11.5 * view.charWidth, y: y), behind, appearance))
        if mode == .unified {
            #expect(isColor(pixel(rep, scale, x: origin + 5 * view.charWidth, y: Theme.lineHeight + 1), Theme.removedRow, appearance))
        }
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua], DiffMode.allCases)
    func matchesAreDrawnOverRowsMarksAndTheSelection(_ name: NSAppearance.Name, _ mode: DiffMode) {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.controller.mode = mode
        // "ab" twice on the changed line, the first in the part that differs and in the selection.
        fixture.show(FileDiff(old: TextLines("a\n\tx ab\n"), new: TextLines("a\n\tabab ab\n"), hunks: [Hunk(old: 1..<2, new: 1..<2)]))
        let view = fixture.codeView
        let row = mode == .unified ? 2 : 1
        view.setSelection(from: TextPosition(row: row, utf16Offset: 0), to: TextPosition(row: row, utf16Offset: 4))
        let found = FindIndex(view.diff!).search("ab", in: mode)
        let onTheLine = found.matches.filter { $0.side == .new && $0.line == 1 }
        #expect(onTheLine.map(\.range) == [1..<3, 3..<5, 6..<8])
        view.highlights = FindHighlights(found: found, current: onTheLine[1])
        let (rep, scale, appearance) = renderExact(fixture, name)
        let origin = view.columns.last!.textOrigin
        func color(at column: CGFloat, _ y: CGFloat) -> [CGFloat] {
            pixel(rep, scale, x: origin + column * view.charWidth, y: CGFloat(row) * Theme.lineHeight + y)
        }
        // A tab is four columns wide. The inner edge of a row has no glyphs.
        #expect(isColor(color(at: 5, 2.5), Theme.match, appearance))
        #expect(isColor(color(at: 5, 0.25), Theme.matchEdge, appearance))
        #expect(isColor(color(at: 7, 2.5), Theme.currentMatch, appearance))
        #expect(isColor(color(at: 7, 1), Theme.currentMatchEdge, appearance))
        #expect(isColor(color(at: 10, 2.5), Theme.match, appearance))
        #expect(isColor(color(at: 8.5, 2.5), Theme.addedInline, appearance) || isColor(color(at: 8.5, 2.5), mode == .full ? Theme.background : Theme.addedRow, appearance))
        #expect(isColor(color(at: 2, 2.5), Theme.inactiveSelection, appearance))
    }

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func theOpenedLineHasABandThatLeavesTheGutterAlone(_ name: NSAppearance.Name) {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.controller.mode = .full
        fixture.show(FileDiff(old: TextLines("a\nb\n"), new: TextLines("a\nc\n"), hunks: [Hunk(old: 1..<2, new: 1..<2)]))
        let view = fixture.codeView
        view.drawsMarkedLine = true
        view.markedLine = CodeView.LineKey(side: .new, line: 1)
        let (rep, scale, appearance) = renderExact(fixture, name)
        let line = Theme.lineHeight
        #expect(isColor(pixel(rep, scale, x: 600, y: line + 3), Theme.markedLine, appearance))
        #expect(isColor(pixel(rep, scale, x: 600, y: line + 0.25), Theme.matchEdge, appearance))
        #expect(isColor(pixel(rep, scale, x: 4, y: line + 3), Theme.background, appearance))
        #expect(isColor(pixel(rep, scale, x: 600, y: 3), Theme.background, appearance))
    }

    @Test func selectionIsDrawnOnlyOnItsSide() {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.controller.mode = .split
        fixture.show(CodeFixture.sample(["one line of text", "two"]))
        let view = fixture.codeView
        view.selectionSide = .old
        view.selectAll(nil)
        let (rep, scale, appearance) = renderExact(fixture, .darkAqua)
        let columns = view.columns
        #expect(isColor(pixel(rep, scale, x: columns[0].textOrigin + 4, y: 1), Theme.inactiveSelection, appearance))
        #expect(isColor(pixel(rep, scale, x: columns[1].textOrigin + 4, y: 1), Theme.background, appearance))
    }
}
