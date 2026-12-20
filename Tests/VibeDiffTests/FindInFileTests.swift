import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct FindInFileTests {
    private func text(_ lines: [String]) -> TextLines { TextLines(lines.map { $0 + "\n" }.joined()) }

    /// 100 lines: "key" in 5, 50 (changed, on both sides) and 90. 5 and 90 are in folds, above and below what is first in view.
    private var diff: FileDiff {
        let changed = [40, 45, 50, 55, 60]
        var old = (0..<100).map { changed.contains($0) ? "old \($0)" : "line \($0)" }
        old[5] = "a key here"
        old[50] = "old key"
        old[90] = "key again"
        var new = old
        for line in changed { new[line] = line == 50 ? "new key" : "new \(line)" }
        return FileDiff(old: text(old), new: text(new), hunks: hunks)
    }

    private var hunks: [Hunk] { [40, 45, 50, 55, 60].map { Hunk(old: $0..<($0 + 1), new: $0..<($0 + 1)) } }
    private var hunksAfterTwoNewLines: [Hunk] { [Hunk(old: 0..<0, new: 0..<2)] + hunks.map { Hunk(old: $0.old, new: ($0.old.lowerBound + 2)..<($0.old.upperBound + 2)) } }

    private func open(_ diff: FileDiff, _ mode: DiffMode = .unified, find typed: String? = nil) -> CodeFixture {
        let fixture = CodeFixture()
        fixture.controller.mode = mode
        fixture.show(diff)
        if let typed {
            fixture.controller.openFind()
            type(typed, fixture)
        }
        return fixture
    }

    private func type(_ typed: String, _ fixture: CodeFixture) {
        let editor = fixture.controller.findBar.field.currentEditor() as! NSTextView
        editor.selectAll(nil)
        editor.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func count(_ fixture: CodeFixture) -> String { fixture.controller.findBar.count }
    private func current(_ fixture: CodeFixture) -> FindMatch? { fixture.codeView.highlights.current }

    private func isInView(_ fixture: CodeFixture, _ match: FindMatch?) -> Bool {
        guard let match, let row = fixture.controller.shownRow(of: match) else { return false }
        return fixture.codeView.visibleRowRange.contains(row)
    }

    // MARK: The bar

    @Test func typingMarksEveryMatchAndCounts() {
        let fixture = open(diff, find: "KEY")
        #expect(fixture.controller.isFindBarOpen && count(fixture) == "2/4")
        #expect(fixture.codeView.highlights.found.matches.count == 4)
        #expect(current(fixture)?.side == .old && current(fixture)?.line == 50)
        type("nowhere", fixture)
        #expect(count(fixture) == "No results" && current(fixture) == nil)
        type("", fixture)
        #expect(count(fixture) == "" && fixture.codeView.highlights.found.matches.isEmpty)
    }

    @Test func aLongerTextLooksFromWhereTheSearchBegan() {
        let fixture = open(FileDiff(old: text(["x"]), new: text(["a", "ab", "abc", "ab", "abc"]), hunks: [Hunk(old: 0..<1, new: 0..<5)]), .full)
        fixture.controller.openFind()
        for (typed, line) in [("a", 0), ("ab", 1), ("abc", 2), ("ab", 1), ("a", 0)] {
            type(typed, fixture)
            #expect(current(fixture)?.line == line, "\(typed)")
        }
        fixture.controller.stepFind(.next)
        fixture.controller.stepFind(.next)
        type("abc", fixture)
        #expect(current(fixture)?.line == 2)
    }

    @Test func aMatchInAFoldOpensItWhenItBecomesCurrent() {
        let fixture = open(diff, find: "key")
        let view = fixture.codeView
        let folds = { view.rows.filter { if case .fold = $0 { true } else { false } }.count }
        #expect(folds() == 2)
        fixture.controller.stepFind(.next)
        #expect(count(fixture) == "3/4" && folds() == 2 && current(fixture)?.side == .new)
        fixture.controller.stepFind(.next)
        #expect(count(fixture) == "4/4" && folds() == 1 && current(fixture)?.line == 90 && isInView(fixture, current(fixture)))
        // Round to the first one.
        fixture.controller.stepFind(.next)
        #expect(count(fixture) == "1/4" && folds() == 0 && current(fixture)?.line == 5 && isInView(fixture, current(fixture)))
        fixture.controller.stepFind(.previous)
        #expect(count(fixture) == "4/4" && isInView(fixture, current(fixture)))
    }

    @Test func openingStartsAtTheTopOfTheView() {
        let fixture = open(diff, .full)
        fixture.codeView.scrollToRow(51)
        fixture.controller.find.text = "key"
        fixture.controller.openFind()
        #expect(current(fixture)?.line == 90 && count(fixture) == "3/3")
        fixture.controller.closeFind()
        fixture.codeView.scrollToRow(0)
        fixture.codeView.clearSelection()
        fixture.controller.openFind()
        #expect(current(fixture)?.line == 5)
    }

    @Test func aSelectionWithinALineIsTheText() {
        let fixture = open(diff, .full)
        let view = fixture.codeView
        view.setSelection(from: TextPosition(row: 90, utf16Offset: 0), to: TextPosition(row: 90, utf16Offset: 3))
        fixture.controller.openFind()
        #expect(fixture.controller.findBar.field.stringValue == "key" && current(fixture)?.line == 90 && count(fixture) == "3/3")
        // A selection over more lines is not a text to look for.
        view.setSelection(from: TextPosition(row: 3, utf16Offset: 0), to: TextPosition(row: 4, utf16Offset: 2))
        fixture.controller.openFind()
        #expect(fixture.controller.findBar.field.stringValue == "key" && count(fixture) == "3/3")
    }

    @Test func inSplitModeTheLeftHalfComesFirst() {
        let fixture = open(diff, .split, find: "key")
        #expect(count(fixture) == "3/6")
        var seen: [String] = []
        for _ in 0..<6 {
            seen.append("\(current(fixture)!.line)\(current(fixture)!.column == .old ? "L" : "R")")
            #expect(isInView(fixture, current(fixture)))
            fixture.controller.stepFind(.next)
        }
        #expect(seen == ["50L", "50R", "90L", "90R", "5L", "5R"])
    }

    @Test func closingSelectsTheMatchAndTheKeysGoOn() {
        let fixture = open(diff, find: "key")
        var beeps = 0
        fixture.controller.onNothingFound = { beeps += 1 }
        fixture.controller.closeFind()
        let view = fixture.codeView
        #expect(!fixture.controller.isFindBarOpen && view.highlights.found.matches.isEmpty && view.selectedString == "key")
        #expect(view.rows[view.head!.row] == .removed(old: 50))
        fixture.controller.stepFind(.next)
        #expect(view.rows[view.head!.row] == .added(new: 50))
        fixture.controller.stepFind(.next)
        #expect(view.rows[view.head!.row].newLine == 90 && view.visibleRowRange.contains(view.head!.row))
        fixture.controller.stepFind(.previous)
        fixture.controller.stepFind(.previous)
        fixture.controller.stepFind(.previous)
        #expect(view.rows[view.head!.row].newLine == 5 && beeps == 0)
        fixture.controller.find.text = "nowhere"
        fixture.controller.stepFind(.next)
        #expect(beeps == 1)
    }

    @Test func theBarLeavesTheHeaderVisible() throws {
        let fixture = open(diff)
        func header() throws -> [Int] {
            let root = fixture.controller.view
            let area = NSRect(x: 0, y: 0, width: 200, height: CodeViewController.headerHeight - 2)
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            var seen: [Int] = []
            for y in 0..<Int(area.height * scale) {
                for x in 0..<Int(area.width * scale) {
                    var samples = [Int](repeating: 0, count: 5)
                    rep.getPixel(&samples, atX: x, y: y)
                    seen.append(samples[0])
                }
            }
            return seen
        }
        let before = try header()
        #expect(Set(before).count > 1)
        fixture.controller.openFind()
        #expect(try header() == before)
    }

    @Test func theIndexIsKeptOnlyWhileItsFileIsShown() {
        let fixture = open(diff, find: "key")
        var made = 0
        let make = fixture.controller.makeIndex
        fixture.controller.makeIndex = { made += 1; return make($0) }
        fixture.controller.closeFind()
        for _ in 0..<3 { fixture.controller.stepFind(.next) }
        #expect(made == 0 && fixture.codeView.selectedString == "key")
        fixture.controller.openFind()
        fixture.controller.closeFind()
        #expect(made == 0)

        // Another version of the file, then a message: nothing of the old text stays.
        fixture.show(FileDiff(old: diff.old, new: text(["key"]), hunks: [Hunk(old: 0..<100, new: 0..<1)]))
        #expect(fixture.controller.find.index == nil)
        fixture.controller.stepFind(.next)
        fixture.controller.stepFind(.next)
        #expect(made == 1 && fixture.controller.find.index != nil)
        fixture.controller.apply(selection: ChangedFile(path: "c.bin", status: .modified), loaded: .message("Binary file"), hasChanges: true)
        #expect(fixture.controller.find.index == nil)
    }

    // MARK: Following the file

    @Test func aRefreshKeepsTheCurrentMatch() {
        let fixture = open(diff, .full, find: "key")
        fixture.controller.stepFind(.next)
        #expect(current(fixture)?.line == 90 && count(fixture) == "3/3")
        fixture.codeView.scrollToRow(80, offset: 5)
        var lines = diff.new.text.split(separator: "\n").map(String.init)
        lines.insert(contentsOf: ["key one", "key two"], at: 0)
        fixture.show(FileDiff(old: diff.old, new: text(lines), hunks: hunksAfterTwoNewLines))
        #expect(current(fixture)?.line == 92 && count(fixture) == "5/5")
        #expect(fixture.codeView.firstVisibleRow == 82 && fixture.codeView.firstVisibleOffset == 5)

        // The match itself is gone: the next one takes over, here round to the first.
        lines[92] = "nothing"
        fixture.show(FileDiff(old: diff.old, new: text(lines), hunks: hunksAfterTwoNewLines + [Hunk(old: 90..<91, new: 92..<93)]))
        #expect(current(fixture)?.line == 0 && count(fixture) == "1/4")
    }

    @Test func aRefreshThatFoldsTheCurrentLineKeepsItOpen() {
        var lines = diff.new.text.split(separator: "\n").map(String.init)
        lines[88] = "changed"
        let more = FileDiff(old: diff.old, new: text(lines), hunks: hunks + [Hunk(old: 88..<89, new: 88..<89)])
        let fixture = open(more, find: "key again")
        #expect(current(fixture)?.line == 90)
        fixture.show(diff)
        #expect(current(fixture)?.line == 90 && isInView(fixture, current(fixture)))
    }

    @Test func aChangeOfModeKeepsTheMatchAndItsHeight() {
        let fixture = open(diff, find: "key")
        fixture.controller.stepFind(.next)
        fixture.controller.stepFind(.next)
        let view = fixture.codeView
        #expect(current(fixture)?.line == 90)
        let height = Double(fixture.controller.shownRow(of: current(fixture)!)!) - view.topRow
        for (mode, count) in [(DiffMode.split, "6/6"), (.full, "3/3"), (.split, "6/6"), (.unified, "4/4")] {
            fixture.controller.mode = mode
            #expect(current(fixture)?.line == 90 && self.count(fixture) == count, "\(mode) \(self.count(fixture))")
            let row = Double(fixture.controller.shownRow(of: current(fixture)!)!)
            #expect(abs(row - view.topRow - height) < 1.01 || view.visibleRowRange.contains(Int(row)), "\(mode)")
        }
        // A removed line does not exist in full file mode: the next match takes over.
        fixture.controller.stepFind(.previous)
        fixture.controller.stepFind(.previous)
        #expect(current(fixture)?.side == .old)
        fixture.controller.mode = .full
        #expect(current(fixture)?.side == .new && current(fixture)?.line == 50)
    }

    @Test func aMatchFoundInFullModeStaysOpenInUnified() {
        let fixture = open(diff, .full, find: "key here")
        #expect(current(fixture)?.line == 5)
        fixture.controller.mode = .unified
        #expect(current(fixture)?.line == 5 && isInView(fixture, current(fixture)))
    }

    @Test func anotherFileIsSearchedWithoutOpeningItsFolds() {
        let fixture = open(diff, find: "key")
        fixture.controller.apply(selection: ChangedFile(path: "b.swift", status: .modified), loaded: nil, hasChanges: true)
        #expect(count(fixture) == "" && fixture.codeView.highlights.found.matches.isEmpty)
        let before = (0..<100).map { $0 == 90 ? "key" : "line \($0)" }
        fixture.show(FileDiff(old: text(before), new: text(before.map { $0 == "line 50" ? "changed" : $0 }), hunks: [Hunk(old: 50..<51, new: 50..<51)]), path: "b.swift")
        let rows = fixture.codeView.rows.count
        #expect(count(fixture) == "\u{2013}/1" && current(fixture) == nil)
        fixture.controller.stepFind(.next)
        #expect(count(fixture) == "1/1" && fixture.codeView.rows.count > rows && isInView(fixture, current(fixture)))
        // A message has nothing to find.
        fixture.controller.apply(selection: ChangedFile(path: "c.bin", status: .modified), loaded: .message("Binary file"), hasChanges: true)
        #expect(count(fixture) == "")
        fixture.controller.stepFind(.next)
        type("a", fixture)
        #expect(count(fixture) == "")
    }

    // MARK: Long lines

    @Test func matchesPastTheCutAndFarRightComeIntoView() {
        let long = String(repeating: "x", count: 1500) + "far" + String(repeating: "y", count: 3000) + "cut off"
        for mode in DiffMode.allCases {
            let fixture = open(FileDiff(old: text(["a"]), new: text(["a", long]), hunks: [Hunk(old: 1..<1, new: 1..<2)]), mode, find: "far")
            let view = fixture.codeView
            let column = view.columns.last!
            let x = column.textOrigin + 1500 * view.charWidth
            #expect(view.visibleRect.minX > 0 && x > column.textMinX && x < column.maxX, "\(mode)")
            type("cut off", fixture)
            #expect(count(fixture) == "1/1")
            let end = view.columns.last!.textOrigin + 2000 * view.charWidth
            #expect(end > view.columns.last!.textMinX && end < view.columns.last!.maxX + 1, "\(mode)")
            type("a", fixture)
            #expect(view.visibleRect.minX == 0)
            fixture.draw()
        }
    }

    @Test func manyMatchesOnOneLineDrawOnlyWhatIsInView() {
        let fixture = open(FileDiff(old: text(["a"]), new: text(["a", String(repeating: "x", count: 200_000)]), hunks: [Hunk(old: 1..<1, new: 1..<2)]), find: "x")
        #expect(count(fixture) == "1/200000")
        let start = ContinuousClock.now
        for _ in 0..<5 { fixture.draw() }
        // Drawing every match takes seconds; the limit is far from both.
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    // MARK: Input methods

    @Test func nothingHappensWhileAWordIsComposed() {
        let fixture = open(diff, find: "key")
        let editor = fixture.controller.findBar.field.currentEditor() as! NSTextView
        let none = NSRange(location: NSNotFound, length: 0)
        editor.selectAll(nil)
        editor.setMarkedText("vie", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        let field = fixture.controller.findBar.field
        // AppKit also reports changes of text that is still being composed.
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(fixture.controller.find.text == "key" && editor.hasMarkedText())
        #expect(!fixture.controller.findBar.field.control(fixture.controller.findBar.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(fixture.controller.isFindBarOpen && count(fixture) == "2/4")
        editor.insertText("việt", replacementRange: none)
        #expect(fixture.controller.find.text == "việt" && count(fixture) == "No results")
    }

    // MARK: Keys in a window

    @Test func keysWorkFromTheTerminalAndEscapeGoesBack() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        fixture.makeRepo(changing: ["a.txt": [10, 40]])
        let controller = fixture.open(command: nil)
        let keyboard = Keyboard(controller)
        #expect(await waitUntil { !controller.code.codeView.rows.isEmpty })
        keyboard.show(4)
        #expect(controller.terminal.hasFocus)
        keyboard.findNext()
        #expect(!controller.code.isFindBarOpen && !controller.code.codeView.hasSelection)
        keyboard.find()
        #expect(controller.code.isFindBarOpen && !controller.terminal.hasFocus)
        keyboard.type("changed")
        #expect(controller.code.findBar.count == "1/2")
        keyboard.enter()
        #expect(controller.code.findBar.count == "2/2")
        keyboard.findNext()
        keyboard.findPrevious()
        #expect(controller.code.findBar.count == "2/2")
        // The other shortcuts go on working.
        keyboard.optionDown()
        #expect(controller.code.codeView.markedChange != nil)
        keyboard.press("3", code: 20, [.control, .command])
        #expect(controller.code.mode == .full && controller.code.findBar.count == "2/2")
        keyboard.escape()
        #expect(!controller.code.isFindBarOpen && controller.terminal.hasFocus)
        keyboard.findPrevious()
        #expect(controller.terminal.hasFocus && controller.code.codeView.selectedString == "changed" && controller.code.codeView.head?.row == 10)

        // From the code, Escape closes the bar as well; the focus was not in the field, so it stays.
        keyboard.find()
        keyboard.show(7)
        #expect(controller.code.isFindBarOpen)
        keyboard.escape()
        #expect(!controller.code.isFindBarOpen && controller.window?.firstResponder === controller.code.codeView)

        // Opened from the code and closed while the terminal has the focus.
        keyboard.find()
        keyboard.show(4)
        controller.code.findBar.onClose()
        #expect(!controller.code.isFindBarOpen && controller.terminal.hasFocus)
    }

    @Test func undoRedoAndCutWorkInTheFieldsAndNowhereElse() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let output = fixture.folder.appendingPathComponent("typed.txt").path
        fixture.makeRepo(changing: ["a.txt": [10, 40]])
        let controller = fixture.open(command: "sh -c 'while IFS= read -r line; do printf \"%s\\n\" \"$line\" | cat -v >> \(output); done'")
        let keyboard = Keyboard(controller)
        let window = try #require(controller.window)
        #expect(await waitUntil { !controller.code.codeView.rows.isEmpty && controller.hasRunningCommand })
        let items = MainMenu.make(recent: NSMenu()).items[2].submenu!.items
        #expect(items.prefix(8).map { "\($0.title) \($0.keyEquivalent)" } == ["Undo z", "Redo Z", " ", "Cut x", "Copy c", "Copy File Path C", "Paste v", "Select All a"])
        /// What the menu would do now: the object that gets the action, and whether it allows it.
        func isEnabled(_ item: NSMenuItem) -> Bool {
            guard let action = item.action else { return false }
            var responder = window.firstResponder
            while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
            guard let responder else { return false }
            return (responder as? NSMenuItemValidation)?.validateMenuItem(item) ?? (responder as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
        }
        let (undo, redo, cut) = (items[0], items[1], items[3])
        func act(_ item: NSMenuItem) { window.firstResponder?.tryToPerform(item.action!, with: item) }

        let fields = [(controller.code.findBar.field, { keyboard.find() }), (controller.searchPanel.field, { keyboard.searchProject() })]
        for (field, open) in fields {
            open()
            keyboard.type("changed")
            // Undo takes back one event at a time.
            await pump(0.05)
            (window.firstResponder as? NSTextView)?.selectAll(nil)
            #expect(isEnabled(cut))
            act(cut)
            #expect(field.stringValue == "" && NSPasteboard.general.string(forType: .string) == "changed")
            #expect(isEnabled(undo))
            act(undo)
            #expect(field.stringValue == "changed")
            #expect(isEnabled(redo))
            act(redo)
            #expect(field.stringValue == "")
            act(undo)
        }
        #expect(controller.code.find.text == "changed" && controller.code.findBar.count == "1/2")
        keyboard.escape()

        // The fields still hold what could be undone, but not for another view.
        for pane in [2, 1, 4] {
            keyboard.show(pane)
            for item in [undo, redo, cut] { #expect(!isEnabled(item), "\(item.title) in pane \(pane)") }
        }
        #expect(controller.code.findBar.field.stringValue == "changed")
        #expect(controller.terminal.hasFocus)
        keyboard.press("z", code: 6, .command)
        keyboard.press("Z", code: 6, [.command, .shift])
        keyboard.press("x", code: 7, .command)
        keyboard.press("k", code: 40, [])
        keyboard.press("\r", code: 36, [])
        let typed = { (try? String(contentsOfFile: output, encoding: .utf8)) ?? "" }
        #expect(await waitUntil { typed().contains("\n") })
        #expect(typed() == "k\n")
    }
}
