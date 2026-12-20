import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@MainActor
final class CodeFixture {
    let window: NSWindow
    let controller: CodeViewController
    let model: ProjectModel
    var codeView: CodeView { controller.codeView }

    let syntax: SyntaxColors

    init(width: CGFloat = 800, height: CGFloat = 400, syntax: SyntaxColors = SyntaxColors()) {
        PrivatePasteboard.install()
        NSApplication.shared.setActivationPolicy(.accessory)
        model = ProjectModel(folder: FileManager.default.temporaryDirectory)
        self.syntax = syntax
        controller = CodeViewController(model: model, syntax: syntax)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: height))
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    deinit { MainActor.assumeIsolated { window.close() } }

    static func lines(_ range: Range<Int>, replacing replaced: [Int: String] = [:]) -> String {
        range.map { (replaced[$0] ?? "line \($0)") + "\n" }.joined()
    }

    /// A file of `count` lines where the given lines changed, with the hunks a zero-context git diff gives.
    static func diff(count: Int, changed: [Int], old oldText: String? = nil, new newText: String? = nil) -> FileDiff {
        let old = TextLines(oldText ?? lines(0..<count))
        let new = TextLines(newText ?? lines(0..<count, replacing: Dictionary(uniqueKeysWithValues: changed.map { ($0, "changed \($0)") })))
        return FileDiff(old: old, new: new, hunks: changed.map { Hunk(old: $0..<($0 + 1), new: $0..<($0 + 1)) })
    }

    /// Lines that stay the same, then one changed line, so the lines are drawn as context rows.
    static func sample(_ lines: [String]) -> FileDiff {
        let same = lines.map { $0 + "\n" }.joined()
        return FileDiff(old: TextLines(same + "z\n"), new: TextLines(same + "Z\n"),
                        hunks: [Hunk(old: lines.count..<(lines.count + 1), new: lines.count..<(lines.count + 1))])
    }

    /// Every fifth line changed, so no fold hides lines and the file is taller than the window.
    static func spread(_ count: Int, from first: Int = 5) -> [Int] { Array(stride(from: first, to: count, by: 5)) }

    func show(_ diff: FileDiff, path: String = "a.swift", oldPath: String? = nil) {
        controller.apply(selection: ChangedFile(path: path, oldPath: oldPath, status: .modified), loaded: .diff(diff), hasChanges: true)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func point(row: Int, utf16 column: Int = 0, in view: CodeView? = nil) -> NSPoint {
        let view = view ?? codeView
        let x = view.textOrigin + CGFloat(column) * view.charWidth + 1
        return view.convert(NSPoint(x: x, y: CGFloat(row) * Theme.lineHeight + 4), to: nil)
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1, shift: Bool = false, at time: TimeInterval = 0) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: shift ? .shift : [], timestamp: time,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    func click(_ point: NSPoint, clicks: Int = 1, shift: Bool = false) {
        codeView.mouseDown(with: mouse(.leftMouseDown, point, clicks: clicks, shift: shift))
        codeView.mouseUp(with: mouse(.leftMouseUp, point, clicks: clicks, shift: shift))
    }

    /// Draws the visible area now, as a window that is on screen would.
    func draw() {
        guard let rep = codeView.bitmapImageRepForCachingDisplay(in: codeView.visibleRect) else { return }
        codeView.cacheDisplay(in: codeView.visibleRect, to: rep)
    }

    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        codeView.keyDown(with: event)
    }
}

@Suite(.serialized) @MainActor
struct CodeViewTests {
    @Test func emptyStates() {
        let fixture = CodeFixture()
        fixture.controller.apply(selection: nil, loaded: nil, hasChanges: true)
        #expect(fixture.controller.message == "Select a file")
        fixture.controller.apply(selection: nil, loaded: nil, hasChanges: false)
        #expect(fixture.controller.message == "No changes")
        #expect(!fixture.controller.isShowingCode)
        let file = ChangedFile(path: "docs/a.bin", status: .modified)
        fixture.controller.apply(selection: file, loaded: .message("Binary file"), hasChanges: true)
        #expect(fixture.controller.message == "Binary file")
        #expect(fixture.controller.headerPath == "docs/a.bin")
        fixture.controller.apply(selection: file, loaded: .diff(FileDiff(old: TextLines(""), new: TextLines(""), hunks: [])), hasChanges: true)
        #expect(fixture.controller.message == "Empty file")
    }

    @Test func saysNothingChangedOnlyWhenThatIsKnown() async {
        let fixture = WindowFixture()
        fixture.showsUnversioned = true
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        #expect(controller.code.message == nil)
        #expect(await waitUntil { controller.model.errorMessage != nil })
        #expect(controller.code.message == ProjectModel.notARepositoryMessage)
        fixture.git(["init", "-q", "-b", "main"])
        #expect(await waitUntil { controller.code.message == "No changes" })

        fixture.write("a.txt", "one\n")
        #expect(await waitUntil { controller.code.isShowingCode })
        controller.model.selection = nil
        #expect(controller.code.message == "Select a file")
        // Git fails: the list is old, so the error is what counts.
        try? "broken".write(to: fixture.folder.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        #expect(await waitUntil { controller.model.errorMessage != nil })
        #expect(controller.code.message == controller.model.errorMessage)
    }

    @Test func headerShowsPathRenameAndCountsFromHunks() {
        let fixture = CodeFixture()
        let old = TextLines("a\nb\nc\nd\n")
        let new = TextLines("a\nX\nY\nd\n")
        let diff = FileDiff(old: old, new: new, hunks: [Hunk(old: 1..<3, new: 1..<3), Hunk(old: 3..<3, new: 3..<3)])
        fixture.show(diff, path: "new/name.swift", oldPath: "old/name.swift")
        #expect(fixture.controller.headerPath == "old/name.swift \u{2192} new/name.swift")
        #expect(fixture.controller.headerCounts.string == "+2  \u{2212}2")
        #expect(fixture.controller.isShowingCode)
        #expect(fixture.controller.message == nil)
    }

    @Test func newFileStartsAtTheFirstChange() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 600, changed: [200] + CodeFixture.spread(600, from: 300)))
        let rows = fixture.codeView.rows
        let change = rows.firstIndex { if case .removed = $0 { true } else { false } }!
        #expect(fixture.codeView.firstVisibleRow == change - CodeViewController.rowsAboveFirstChange)
        #expect(fixture.codeView.visibleText.contains("changed 200"))
        #expect(fixture.codeView.visibleText.contains("line 197"))
    }

    @Test func refreshKeepsTheTopLineWhereItIs() {
        let fixture = CodeFixture()
        let changed = CodeFixture.spread(400)
        fixture.show(CodeFixture.diff(count: 400, changed: changed))
        let context = fixture.codeView.rows.firstIndex { if case .context(let old, _) = $0 { old == 102 } else { false } }!
        fixture.codeView.scrollToRow(context, offset: 5)
        let top = fixture.codeView.visibleText.split(separator: "\n").first.map(String.init)
        #expect(fixture.codeView.firstVisibleOffset == 5)

        let edited = "new a\nnew b\nnew c\n" + CodeFixture.lines(0..<400, replacing: Dictionary(uniqueKeysWithValues: changed.map { ($0, "changed \($0)") }))
        let hunks = [Hunk(old: 0..<0, new: 0..<3)] + changed.map { Hunk(old: $0..<($0 + 1), new: ($0 + 3)..<($0 + 4)) }
        fixture.show(FileDiff(old: TextLines(CodeFixture.lines(0..<400)), new: TextLines(edited), hunks: hunks))
        #expect(fixture.codeView.visibleText.split(separator: "\n").first.map(String.init) == top)
        #expect(fixture.codeView.firstVisibleOffset == 5)
    }

    @Test func topRowThatIsRemovedMovesToTheNearestNewLine() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 400, changed: CodeFixture.spread(400)))
        let removedRow = fixture.codeView.rows.firstIndex { if case .removed(let old) = $0 { old == 100 } else { false } }!
        fixture.codeView.scrollToRow(removedRow)
        fixture.show(CodeFixture.diff(count: 400, changed: CodeFixture.spread(400) + [2]))
        let first = fixture.codeView.visibleText.split(separator: "\n").first.map(String.init)
        #expect(first == "line 100" || first == "changed 100")
    }

    @Test func expandedSectionsSurviveARefreshAndResetForAnotherFile() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        guard case .fold(let id, _) = fixture.codeView.rows[0] else { Issue.record("no fold"); return }
        fixture.codeView.onToggleFold?(id)
        let expandedCount = fixture.codeView.rows.count
        #expect(expandedCount > 50)

        let edited = "inserted\n" + CodeFixture.lines(0..<100, replacing: [50: "changed 50"])
        fixture.show(FileDiff(old: TextLines(CodeFixture.lines(0..<100)), new: TextLines(edited),
                              hunks: [Hunk(old: 0..<0, new: 0..<1), Hunk(old: 50..<51, new: 51..<52)]))
        #expect(fixture.codeView.rows.count > 50)
        #expect(!fixture.codeView.rows.contains { if case .fold(let id, _) = $0 { id < 40 } else { false } })

        fixture.show(CodeFixture.diff(count: 100, changed: [50]), path: "other.swift")
        guard case .fold = fixture.codeView.rows[0] else { Issue.record("fold expected again"); return }
    }

    @Test func clickingFoldRowExpandsIt() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        let before = fixture.codeView.rows.count
        fixture.codeView.scrollToRow(0)
        fixture.click(fixture.point(row: 0))
        #expect(fixture.codeView.rows.count > before)
    }

    @Test func dragSelectsAndCopiesCodeOnly() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: CodeFixture.spread(100)))
        let removed = fixture.codeView.rows.firstIndex { if case .removed(let old) = $0 { old == 50 } else { false } }!
        fixture.codeView.scrollToRow(removed - 3)
        let start = fixture.point(row: removed - 1, utf16: 0)
        let end = fixture.point(row: removed + 2, utf16: 4)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, start))
        fixture.codeView.mouseDragged(with: fixture.mouse(.leftMouseDragged, end))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, end))
        NSPasteboard.general.clearContents()
        fixture.codeView.copy(nil)
        let copied = NSPasteboard.general.string(forType: .string)
        #expect(copied == "line 49\nline 50\nchanged 50\nline")
        #expect(copied?.split(separator: "\n").count == 4)
        #expect(copied?.contains("+") == false)
    }

    @Test func doubleClickSelectsWordTripleClickSelectsLine() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.sample(["let $total_2 = 1"]))
        func at(_ column: Int) -> NSPoint { fixture.point(row: 0, utf16: column) }
        fixture.click(at(1), clicks: 2)
        #expect(fixture.codeView.selectedString == "let")
        fixture.click(at(6), clicks: 2)
        #expect(fixture.codeView.selectedString == "$total_2")
        fixture.click(at(6), clicks: 3)
        #expect(fixture.codeView.selectedString == "let $total_2 = 1")
        fixture.click(at(6))
        #expect(!fixture.codeView.hasSelection)
        fixture.click(at(1))
        fixture.click(at(8), shift: true)
        #expect(fixture.codeView.selectedString == "et $tot")
    }

    @Test func selectAllCopiesEveryRowsCode() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 3, changed: [1]))
        fixture.codeView.selectAll(nil)
        #expect(fixture.codeView.selectedString == "line 0\nline 1\nchanged 1\nline 2")
    }

    @Test func selectionSurvivesOnlyWhenTheTextDidNotChange() {
        let fixture = CodeFixture()
        let diff = CodeFixture.diff(count: 100, changed: [50])
        fixture.show(diff)
        fixture.codeView.scrollToRow(0)
        fixture.codeView.setSelection(from: TextPosition(row: 1, utf16Offset: 1), to: TextPosition(row: 2, utf16Offset: 3))
        let text = fixture.codeView.selectedString
        guard case .fold(let id, _) = fixture.codeView.rows[0] else { Issue.record("no fold"); return }
        fixture.codeView.onToggleFold?(id)
        #expect(fixture.codeView.selectedString == text)
        fixture.show(CodeFixture.diff(count: 100, changed: [50, 70]))
        #expect(!fixture.codeView.hasSelection)
    }

    @Test func draggingPastTheEdgeKeepsScrollingWhileThePointerStays() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 2000, changed: CodeFixture.spread(2000)))
        fixture.codeView.scrollToRow(0)
        let start = fixture.point(row: 2)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, start))
        let below = NSPoint(x: start.x, y: start.y - 600)   // window coordinates are not flipped: lower is smaller y
        fixture.codeView.mouseDragged(with: fixture.mouse(.leftMouseDragged, below))
        let first = fixture.codeView.firstVisibleRow
        for _ in 0..<20 { fixture.codeView.autoscrollTick() }
        #expect(fixture.codeView.firstVisibleRow > first)
        #expect(fixture.codeView.selectedString.split(separator: "\n").count > 20)
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, below))
    }

    @Test func longLinesAreCutOnScreenButCopyInFull() {
        let fixture = CodeFixture()
        let long = String(repeating: "abcdefghij", count: 5000)
        fixture.show(CodeFixture.sample([long]))
        fixture.codeView.selectAll(nil)
        #expect(fixture.codeView.selectedString == long + "\nz\nZ")
        #expect(fixture.codeView.frame.width < 2200 * 9)
        let end = fixture.codeView.position(at: NSPoint(x: 100_000, y: 4))
        #expect(end == TextPosition(row: 0, utf16Offset: long.utf16.count))
    }

    @Test func drawnLineWiderThanTheEstimateWidensTheView() async {
        let fixture = CodeFixture()
        // CJK radicals are wide, but the cheap estimate counts them as one column.
        let line = String(repeating: "\u{2E80}", count: 400)
        fixture.show(CodeFixture.sample([line]))
        let before = fixture.codeView.frame.width
        fixture.draw()
        #expect(await waitUntil { fixture.codeView.frame.width > before + 500 })
    }

    @Test func tabsAreFourColumnsWide() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.sample(["\tx"]))
        let view = fixture.codeView
        func offset(atColumn column: CGFloat) -> Int {
            view.position(at: NSPoint(x: view.textOrigin + column * view.charWidth, y: 4)).utf16Offset
        }
        #expect(offset(atColumn: 1.2) == 0)
        #expect(offset(atColumn: 2.8) == 1)
        #expect(offset(atColumn: 3.6) == 1)
        #expect(offset(atColumn: 4.6) == 2)
    }

    @Test func keysScroll() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 2000, changed: CodeFixture.spread(2000)))
        fixture.codeView.scrollToRow(0)
        fixture.key(121)
        let afterPage = fixture.codeView.firstVisibleRow
        #expect(afterPage > 5)
        fixture.key(125)
        #expect(fixture.codeView.firstVisibleRow >= afterPage)
        fixture.key(126)
        fixture.key(116)
        fixture.key(119)
        #expect(fixture.codeView.firstVisibleRow > fixture.codeView.rows.count - 40)
        fixture.key(115)
        #expect(fixture.codeView.firstVisibleRow == 0)
    }

    @Test func exposesVisibleTextToAccessibility() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 30, changed: [10]))
        #expect(fixture.codeView.isAccessibilityElement())
        #expect(fixture.codeView.accessibilityRole() == .textArea)
        #expect((fixture.codeView.accessibilityValue() as? String)?.contains("changed 10") == true)
    }

    @Test func colorSourceIsAskedOncePerSideAndRangeAndRebuildsWhenItChanges() {
        let fixture = CodeFixture()
        var asked: [(LineSide, Range<Int>)] = []
        fixture.show(CodeFixture.diff(count: 40, changed: CodeFixture.spread(40)))
        fixture.draw()
        fixture.codeView.colorSource = { side, lines in
            asked.append((side, lines))
            return lines.map { _ in [ColoredRange(range: 0..<3, color: .red)] }
        }
        fixture.draw()
        let sides = Set(asked.map { $0.0 == .old ? "old" : "new" })
        #expect(sides == ["old", "new"])
        #expect(asked.count == 2)
        #expect(asked.allSatisfy { $0.1.count > 5 })
        asked = []
        fixture.draw()
        #expect(asked.isEmpty)
        fixture.codeView.invalidateColors()
        fixture.draw()
        #expect(asked.count == 2)
    }

    @Test func colorSourceIsNotAskedForLinesHiddenByAFold() {
        let fixture = CodeFixture()
        var asked: [(LineSide, Range<Int>)] = []
        fixture.codeView.colorSource = { side, lines in
            asked.append((side, lines))
            return lines.map { _ in [] }
        }
        fixture.show(CodeFixture.diff(count: 6000, changed: [2, 5990]))
        fixture.draw()
        #expect(fixture.codeView.rows.count < 25)
        #expect(asked.contains { $0.0 == .new && $0.1.contains(5990) } && asked.contains { $0.0 == .new && $0.1.contains(0) })
        for (side, lines) in asked { #expect(!lines.overlaps(100..<5900) && lines.count < 20, "\(side) \(lines)") }
    }

    @Test func colorSourceIsNotAskedForLinesTooLongToColor() {
        let fixture = CodeFixture()
        var asked: [Range<Int>] = []
        fixture.codeView.colorSource = { _, lines in
            asked.append(lines)
            return lines.map { _ in [] }
        }
        let minified = "x=[" + String(repeating: "1,", count: 1500) + "]"
        fixture.show(CodeFixture.sample(["const a = 1", minified, "const b = 2"]))
        fixture.draw()
        #expect(asked.contains { $0.contains(0) } && asked.contains { $0.contains(2) })
        #expect(!asked.contains { $0.contains(1) }, "\(asked)")
    }

    @Test func removedAndMissingColorResultsAreTolerated() {
        let fixture = CodeFixture()
        fixture.codeView.colorSource = { _, _ in [] }
        fixture.show(CodeFixture.sample(["a", "b"]))
        fixture.draw()
        #expect(fixture.codeView.visibleText.contains("a"))
    }

    @Test func themeColorsDifferBetweenLightAndDark() {
        func value(_ color: NSColor, _ name: NSAppearance.Name) -> [CGFloat] {
            var result: [CGFloat] = []
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                let c = color.usingColorSpace(.sRGB)!
                result = [c.redComponent, c.greenComponent, c.blueComponent]
            }
            return result
        }
        for color in [Theme.text, Theme.background, Theme.addedRow, Theme.removedRow, Theme.foldRow, Theme.selection, Theme.gutterText] {
            #expect(value(color, .aqua) != value(color, .darkAqua))
        }
    }

    @Test func topRowInsideARemovedBlockStaysOnThatRow() {
        let fixture = CodeFixture(width: 800, height: 100)
        let old = TextLines(CodeFixture.lines(0..<300))
        func make(extraChange: Bool) -> FileDiff {
            let kept = (0..<300).filter { !(100..<105).contains($0) }.map { ($0 == 250 && extraChange ? "changed 250" : "line \($0)") + "\n" }.joined()
            var hunks = [Hunk(old: 100..<105, new: 100..<100)]
            if extraChange { hunks.append(Hunk(old: 250..<251, new: 245..<246)) }
            return FileDiff(old: old, new: TextLines(kept), hunks: hunks)
        }
        fixture.show(make(extraChange: false))
        let third = fixture.codeView.rows.firstIndex { $0 == .removed(old: 102) }!
        fixture.codeView.scrollToRow(third, offset: 4)
        fixture.show(make(extraChange: true))
        let top = fixture.codeView.rows[fixture.codeView.firstVisibleRow]
        #expect(top == .removed(old: 102))
        #expect(fixture.codeView.firstVisibleOffset == 4)
    }

    @Test func clickingTheGutterAfterScrollingSidewaysSelectsFromColumnZero() {
        let fixture = CodeFixture(width: 500, height: 300)
        let long = String(repeating: "abcdefghij", count: 40)
        fixture.show(CodeFixture.sample([long]))
        let view = fixture.codeView
        fixture.controller.scrollView.contentView.scroll(to: NSPoint(x: 600, y: 0))
        fixture.controller.scrollView.reflectScrolledClipView(fixture.controller.scrollView.contentView)
        let gutterPoint = view.convert(NSPoint(x: view.visibleRect.minX + 10, y: 4), to: nil)
        fixture.click(gutterPoint, clicks: 3)
        #expect(view.selectedString == long)
        fixture.click(gutterPoint)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, gutterPoint))
        #expect(view.position(at: view.convert(gutterPoint, from: nil)) == TextPosition(row: 0, utf16Offset: 0))
    }

    @Test func dragThatStartsOnAFoldRowDoesNotExtendThePreviousSelection() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        fixture.codeView.setSelection(from: TextPosition(row: 1, utf16Offset: 0), to: TextPosition(row: 2, utf16Offset: 2))
        let before = fixture.codeView.selectedString
        fixture.codeView.scrollToRow(0)
        let fold = fixture.point(row: 0)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fold))
        fixture.codeView.mouseDragged(with: fixture.mouse(.leftMouseDragged, fixture.point(row: 8, utf16: 3)))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, fixture.point(row: 8, utf16: 3)))
        #expect(!before.isEmpty)
        #expect(fixture.codeView.selectedString == before)
    }

    @Test func secondClickOfADoubleClickOnAFoldDoesNotSelectAWord() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        fixture.codeView.scrollToRow(0)
        let fold = fixture.point(row: 0, utf16: 5)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fold, clicks: 1))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, fold, clicks: 1))
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fold, clicks: 2))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, fold, clicks: 2))
        #expect(!fixture.codeView.hasSelection)
    }

    @Test func secondClickOfADoubleClickDoesNotToggleAnotherFold() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [30, 70]))
        fixture.codeView.scrollToRow(0)
        let foldCount = { fixture.codeView.rows.filter { if case .fold = $0 { true } else { false } }.count }
        #expect(foldCount() == 3)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fixture.point(row: 0), clicks: 1))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, fixture.point(row: 0), clicks: 1))
        #expect(foldCount() == 2)
        let next = fixture.codeView.rows.firstIndex { if case .fold = $0 { true } else { false } }!
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fixture.point(row: next), clicks: 2, at: 0.1))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, fixture.point(row: next), clicks: 2, at: 0.1))
        #expect(foldCount() == 2)
    }

    @Test func foldClickDoesNotSwallowALaterDoubleClick() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [50]))
        fixture.codeView.scrollToRow(0)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fixture.point(row: 0), clicks: 1))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, fixture.point(row: 0), clicks: 1))
        let text = fixture.point(row: 2, utf16: 2)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, text, clicks: 2, at: 30))
        fixture.codeView.mouseUp(with: fixture.mouse(.leftMouseUp, text, clicks: 2, at: 30))
        #expect(fixture.codeView.hasSelection)
    }

    @Test func everyLaterClickOfAFastSequenceIsMeasuredFromThePreviousClick() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 100, changed: [30, 70]))
        fixture.codeView.scrollToRow(0)
        let step = NSEvent.doubleClickInterval * 0.6
        let foldCount = { fixture.codeView.rows.filter { if case .fold = $0 { true } else { false } }.count }
        fixture.click(fixture.point(row: 0), clicks: 1)
        #expect(foldCount() == 2)
        let next = fixture.codeView.rows.firstIndex { if case .fold = $0 { true } else { false } }!
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fixture.point(row: next), clicks: 2, at: step))
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, fixture.point(row: next), clicks: 3, at: step * 2))
        #expect(foldCount() == 2)
    }

    @Test func autoscrollTimerStopsWhenTheViewIsClearedOrReleased() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 2000, changed: CodeFixture.spread(2000)))
        fixture.codeView.scrollToRow(0)
        let start = fixture.point(row: 2)
        let below = NSPoint(x: start.x, y: start.y - 600)
        fixture.codeView.mouseDown(with: fixture.mouse(.leftMouseDown, start))
        fixture.codeView.mouseDragged(with: fixture.mouse(.leftMouseDragged, below))
        #expect(fixture.codeView.isAutoscrolling)
        fixture.codeView.clear()
        #expect(!fixture.codeView.isAutoscrolling)

        weak var weakView: CodeView?
        var timer: Timer?
        autoreleasepool {
            let other = CodeFixture()
            other.show(CodeFixture.diff(count: 2000, changed: CodeFixture.spread(2000)))
            other.codeView.scrollToRow(0)
            let begin = other.point(row: 2)
            other.codeView.mouseDown(with: other.mouse(.leftMouseDown, begin))
            other.codeView.mouseDragged(with: other.mouse(.leftMouseDragged, NSPoint(x: begin.x, y: begin.y - 600)))
            timer = other.codeView.autoscrollTimer
            weakView = other.codeView
            #expect(timer?.isValid == true)
        }
        #expect(weakView == nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        #expect(timer?.isValid != true)
    }

    @Test func rightToLeftSelectionHasAVisibleHighlight() {
        let fixture = CodeFixture(width: 900, height: 400)
        fixture.show(CodeFixture.sample(["\u{05E9}\u{05DC}\u{05D5}\u{05DD} \u{05E2}\u{05D5}\u{05DC}\u{05DD}"]))
        fixture.window.appearance = NSAppearance(named: .darkAqua)
        fixture.codeView.setSelection(from: TextPosition(row: 0, utf16Offset: 0), to: TextPosition(row: 0, utf16Offset: 10))
        let view = fixture.codeView
        let rep = view.bitmapImageRepForCachingDisplay(in: view.visibleRect)!
        view.cacheDisplay(in: view.visibleRect, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.visibleRect.width
        var found = 0
        var expected: [CGFloat] = []
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            // The test window is not key, so the view draws its selection as inactive.
            let c = Theme.inactiveSelection.usingColorSpace(.sRGB)!
            expected = [c.redComponent, c.greenComponent, c.blueComponent]
        }
        for px in Int(view.textOrigin * scale)..<Int((view.textOrigin + 200) * scale) {
            guard let c = rep.colorAt(x: px, y: Int(2 * scale)) else { continue }
            if abs(c.redComponent - expected[0]) < 0.06 && abs(c.greenComponent - expected[1]) < 0.06 && abs(c.blueComponent - expected[2]) < 0.06 { found += 1 }
        }
        #expect(found > 20, "found \(found) selection \(view.selectedString.count) hasSelection \(view.hasSelection) rows \(view.rows.count) sample \(String(describing: rep.colorAt(x: Int((view.textOrigin + 10) * scale), y: Int(2 * scale)))) expected \(expected)")
    }

    @Test func lineCutInsideAnEmojiIsCutBeforeIt() {
        let fixture = CodeFixture()
        let line = String(repeating: "a", count: 1999) + "\u{1F44D}\u{1F3FD}tail"
        fixture.show(CodeFixture.sample([line]))
        fixture.draw()
        let view = fixture.codeView
        let shown = view.displayLine(0)!
        #expect(shown.map.shownLength == 1999)
        #expect(shown.map.length == line.utf16.count)
        view.selectAll(nil)
        #expect(view.selectedString.hasPrefix(line))
    }
}
