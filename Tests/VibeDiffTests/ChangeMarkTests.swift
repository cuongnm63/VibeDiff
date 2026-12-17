import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct ChangeMarkTests {
    private func starts(_ view: CodeView) -> [Int] {
        var result: [Int] = []
        var position = -1
        while let next = FileDiff.nextChange(in: view.rows, after: position) {
            result.append(next)
            position = next
        }
        return result
    }

    private func make(changed: [Int] = [100, 200, 300, 400], count: Int = 600) -> CodeFixture {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: count, changed: changed))
        return fixture
    }

    @Test func visibleChangeIsTheFirstStopAndStepsAdvance() {
        let fixture = make()
        let view = fixture.codeView
        let blocks = starts(view)
        #expect(blocks.count == 4)
        #expect(view.markedChange == nil)
        #expect(fixture.controller.step(.next))
        #expect(view.markedChange?.lowerBound == blocks[0])
        #expect(fixture.controller.step(.next))
        #expect(view.markedChange?.lowerBound == blocks[1])
        #expect(fixture.controller.step(.previous))
        #expect(view.markedChange?.lowerBound == blocks[0])
        #expect(!fixture.controller.step(.previous))
        #expect(view.markedChange?.lowerBound == blocks[0])
    }

    @Test func afterScrollingByHandTheTopOfTheViewDecides() {
        let fixture = make(changed: CodeFixture.spread(600))
        let view = fixture.codeView
        let blocks = starts(view)
        _ = fixture.controller.step(.next)
        _ = fixture.controller.step(.next)
        #expect(view.markedChange?.lowerBound == blocks[1])

        view.scrollToRow(blocks[60] - 2)
        #expect(fixture.controller.step(.next))
        #expect(view.markedChange?.lowerBound == blocks[60])

        view.scrollToRow(blocks[90] + 1)
        #expect(fixture.controller.step(.previous))
        #expect(view.markedChange?.lowerBound == blocks[90])
        view.scrollToRow(0)
        #expect(fixture.controller.step(.next))
        #expect(view.markedChange?.lowerBound == blocks[0])
    }

    @Test func changesInViewDoNotScrollAndTheFirstOneBeyondItLandsAQuarterDown() {
        let fixture = make(changed: CodeFixture.spread(600))
        let view = fixture.codeView
        view.scrollToRow(0)
        var scrolled = 0
        for _ in 0..<20 {
            let before = view.topRow
            #expect(fixture.controller.step(.next))
            let start = Double(view.markedChange!.lowerBound)
            if view.topRow == before { continue }
            scrolled += 1
            #expect(abs(view.topRow - (start - view.visibleRowCount / 4)) <= 0.01)
            // Everything up to here was in view without scrolling.
            #expect(start + 2 > before + view.visibleRowCount - 2 || start < before + 2)
        }
        #expect(scrolled >= 1)
        #expect(view.topRow > 0)
    }

    @Test func barStaysThroughARefreshThatShiftsLinesAndGoesWhenTheChangeIsGone() {
        let fixture = make()
        let view = fixture.codeView
        _ = fixture.controller.step(.next)
        _ = fixture.controller.step(.next)
        #expect(view.markedChange != nil)
        func markedText() -> String? {
            guard let block = view.markedChange else { return nil }
            for case .added(let line) in view.rows[block] { return view.diff?.new[line].description }
            return nil
        }
        #expect(markedText()?.hasPrefix("changed 200") == true)

        let shifted = CodeFixture.diff(count: 601, changed: [], old: CodeFixture.lines(0..<600),
                                       new: "added first\n" + CodeFixture.lines(0..<600, replacing: [100: "changed 100", 200: "changed 200", 300: "changed 300", 400: "changed 400"]))
        let hunks = [100, 200, 300, 400].map { Hunk(old: $0..<($0 + 1), new: ($0 + 1)..<($0 + 2)) } + [Hunk(old: 0..<0, new: 0..<1)]
        fixture.show(FileDiff(old: shifted.old, new: shifted.new, hunks: hunks.sorted { $0.new.lowerBound < $1.new.lowerBound }))
        #expect(markedText()?.hasPrefix("changed 200") == true)

        fixture.show(CodeFixture.diff(count: 600, changed: [100, 300, 400]))
        #expect(view.markedChange == nil)
    }

    @Test func barStaysWhenAFoldOpensAndGoesWithAnotherFile() {
        let fixture = make()
        let view = fixture.codeView
        _ = fixture.controller.step(.next)
        _ = fixture.controller.step(.next)
        let marked = view.rows[view.markedChange!.lowerBound]
        guard case .fold(let id, _) = view.rows[0] else {
            Issue.record("fold expected")
            return
        }
        view.onToggleFold?(id)
        #expect(view.markedChange.map { view.rows[$0.lowerBound] } == marked)

        fixture.show(CodeFixture.diff(count: 600, changed: [100, 200, 300, 400]), path: "other.swift")
        #expect(view.markedChange == nil)
    }

    @Test func barIsDrawnAtTheLeftEdgeOfTheGutterOnlyForTheChange() {
        let fixture = make()
        let view = fixture.codeView
        _ = fixture.controller.step(.next)
        let block = view.markedChange!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.visibleRect)!
        view.cacheDisplay(in: view.visibleRect, to: rep)
        func pixel(row: Int, x: Int) -> [CGFloat] {
            let scale = CGFloat(rep.pixelsWide) / view.visibleRect.width
            let y = (CGFloat(row) - CGFloat(view.firstVisibleRow)) * Theme.lineHeight - view.firstVisibleOffset + Theme.lineHeight / 2
            let c = rep.colorAt(x: Int(CGFloat(x) * scale), y: Int(y * scale))!.usingColorSpace(.sRGB)!
            return [c.redComponent, c.greenComponent, c.blueComponent]
        }
        let marked = pixel(row: block.lowerBound, x: 1)
        let above = pixel(row: block.lowerBound - 2, x: 1)
        #expect(marked != above)
        #expect(pixel(row: block.lowerBound, x: 8) != marked)
    }

    @Test func barStaysWhenARowIsInsertedAtTheFrontOfTheMarkedBlock() {
        let fixture = CodeFixture()
        let old = CodeFixture.lines(0..<20)
        func inserted(_ extra: [String]) -> FileDiff {
            var lines = (0..<20).map { "line \($0)\n" }
            lines.insert(contentsOf: extra.map { $0 + "\n" }, at: 10)
            return FileDiff(old: TextLines(old), new: TextLines(lines.joined()), hunks: [Hunk(old: 10..<10, new: 10..<(10 + extra.count))])
        }
        fixture.show(inserted(["ins A"]))
        _ = fixture.controller.step(.next)
        #expect(fixture.codeView.markedChange?.count == 1)
        fixture.show(inserted(["ins B", "ins A"]))
        #expect(fixture.codeView.markedChange == 5..<7 || fixture.codeView.markedChange?.count == 2)
        #expect(fixture.codeView.markedChange?.lowerBound == FileDiff.nextChange(in: fixture.codeView.rows, after: -1))
    }

    @Test func barColorFollowsAChangeOfTheColorItIsDrawnWith() {
        nonisolated(unsafe) var current = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let fixture = make()
        fixture.codeView.forcedEmphasis = true
        fixture.codeView.changeBarColor = NSColor(name: nil) { _ in current }
        _ = fixture.controller.step(.next)
        func barPixel() -> [CGFloat] {
            let view = fixture.codeView
            let rep = view.bitmapImageRepForCachingDisplay(in: view.visibleRect)!
            view.cacheDisplay(in: view.visibleRect, to: rep)
            let scale = CGFloat(rep.pixelsWide) / view.visibleRect.width
            let row = view.markedChange!.lowerBound
            let y = (CGFloat(row) - CGFloat(view.firstVisibleRow)) * Theme.lineHeight - view.firstVisibleOffset + Theme.lineHeight / 2
            let c = rep.colorAt(x: Int(scale), y: Int(y * scale))!.usingColorSpace(.sRGB)!
            return [c.redComponent, c.greenComponent, c.blueComponent]
        }
        let first = barPixel()
        current = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        fixture.codeView.window?.contentView?.needsDisplay = true
        fixture.codeView.setNeedsDisplay(fixture.codeView.visibleRect)
        #expect(barPixel() != first)
    }
}
