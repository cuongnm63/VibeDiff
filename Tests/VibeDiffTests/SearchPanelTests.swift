import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

/// Searches that answer when the test says so.
@MainActor private final class FakeSearch {
    private(set) var asked: [(text: String, limit: Int)] = []
    private(set) var options: [SearchOptions] = []
    private var waiting: [String: CheckedContinuation<[SearchMatch], Error>] = [:]

    func search(_ text: String, _ wanted: SearchOptions, _ limit: Int) async throws -> [SearchMatch] {
        asked.append((text, limit))
        options.append(wanted)
        return try await withCheckedThrowingContinuation { waiting[text] = $0 }
    }

    func answer(_ text: String, _ result: Result<[SearchMatch], Error>) { waiting.removeValue(forKey: text)?.resume(with: result) }
    func isWaiting(_ text: String) -> Bool { waiting[text] != nil }
}

@Suite(.serialized) @MainActor
struct SearchPanelTests {
    private func match(_ path: String, _ line: Int, _ text: String = "needle") -> SearchMatch { SearchMatch(path: path, line: line, text: text) }

    /// A panel over an empty pane with a fake search.
    private func panel(width: CGFloat = 900) -> (SearchPanel, FakeSearch, NSWindow) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fake = FakeSearch()
        let panel = SearchPanel { try await fake.search($0, $1, $2) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        panel.open(over: window.contentView!)
        return (panel, fake, window)
    }

    private func type(_ text: String, _ panel: SearchPanel) {
        let editor = panel.field.currentEditor() as! NSTextView
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func press(_ command: Selector, _ panel: SearchPanel) {
        (panel.field.currentEditor() as! NSTextView).doCommand(by: command)
    }

    private let down = #selector(NSResponder.moveDown(_:)), up = #selector(NSResponder.moveUp(_:)), enter = #selector(NSResponder.insertNewline(_:))

    @Test func statesFromNothingTypedToResults() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        #expect(panel.state == .idle && !panel.status.isEmpty)
        type("needle", panel)
        #expect(panel.state == .searching && fake.asked.isEmpty)
        #expect(await waitUntil { fake.isWaiting("needle") })
        #expect(fake.asked.map(\.limit) == [501])
        fake.answer("needle", .success([match("a.ts", 1), match("a.ts", 7), match("b.ts", 2)]))
        #expect(await waitUntil { panel.state == .found(count: 3, files: 2, hasMore: false) })
        #expect(panel.status == "3 matches in 2 files" && !panel.isSearching)
        #expect(panel.rows == [.match(match("a.ts", 1)), .match(match("a.ts", 7)), .match(match("b.ts", 2))])
        #expect(panel.table.selectedRow == 0)

        type("none", panel)
        #expect(await waitUntil { fake.isWaiting("none") })
        fake.answer("none", .success([]))
        #expect(await waitUntil { panel.status == "No results" } && panel.rows.isEmpty)

        type("bad", panel)
        #expect(await waitUntil { fake.isWaiting("bad") })
        fake.answer("bad", .failure(GitError(message: "fatal: broken")))
        #expect(await waitUntil { panel.state == .failed("fatal: broken") } && panel.status == "fatal: broken")
        type("  ", panel)
        #expect(panel.state == .idle && !panel.isSearching)
    }

    @Test func aChangeOfTheTextAfterClosingStartsNoSearch() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        type("needle", panel)
        panel.close(restoringFocus: true)
        // The field can still report one, for example when composing ends with the panel.
        panel.field.onChange("needle")
        #expect(panel.state == .idle && !panel.isSearching)
        await pump(0.4)
        #expect(fake.asked.isEmpty)
    }

    @Test func typingWaitsAndOnlyTheLastTextIsSearched() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        // Without a pause between the keys: a busy machine could stretch one past the waiting time.
        for text in ["n", "ne", "nee"] { type(text, panel) }
        let start = ContinuousClock.now
        #expect(await waitUntil { fake.isWaiting("nee") })
        #expect(ContinuousClock.now - start >= .milliseconds(190))
        #expect(fake.asked.map(\.text) == ["nee"])
    }

    @Test func anOlderSearchNeverReplacesANewerOne() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        type("old", panel)
        #expect(await waitUntil { fake.isWaiting("old") })
        type("new", panel)
        fake.answer("old", .success([match("old.ts", 1)]))
        #expect(await waitUntil { fake.isWaiting("new") })
        #expect(panel.rows.isEmpty && panel.state == .searching)
        fake.answer("new", .success([match("new.ts", 1)]))
        #expect(await waitUntil { panel.rows.first == .match(match("new.ts", 1)) })
    }

    @Test func pastTheLimitItSaysSo() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        for (count, hasMore) in [(500, false), (501, true)] {
            type("n\(count)", panel)
            #expect(await waitUntil { fake.isWaiting("n\(count)") })
            fake.answer("n\(count)", .success((1...count).map { match("a.ts", $0) }))
            #expect(await waitUntil { panel.state == .found(count: 500, files: 1, hasMore: hasMore) })
            #expect((panel.status == "500+ matches") == hasMore && panel.rows.count == 500)
        }
    }

    @Test func arrowsMoveInTheResultsAndEnterOpens() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        var opened: [SearchMatch] = []
        panel.onOpen = { opened.append($0) }
        type("needle", panel)
        press(enter, panel)
        #expect(await waitUntil { fake.isWaiting("needle") })
        fake.answer("needle", .success([match("a.ts", 1), match("b.ts", 2), match("b.ts", 3)]))
        #expect(await waitUntil { panel.rows.count == 3 })
        #expect(opened.isEmpty)
        var seen: [Int] = []
        for command in [up, down, down, down, up, up] {
            press(command, panel)
            seen.append(panel.table.selectedRow)
        }
        #expect(seen == [0, 1, 2, 2, 1, 0])
        press(down, panel)
        press(enter, panel)
        #expect(opened == [match("b.ts", 2)])
        #expect(panel.field.currentEditor() != nil)
        // Enter while a newer search runs must not open a line of the older one.
        type("needles", panel)
        press(enter, panel)
        #expect(opened.count == 1)
    }

    @Test func composingSearchesNothingAndKeepsTheKeys() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        var opened = 0
        panel.onOpen = { _ in opened += 1 }
        type("a", panel)
        #expect(await waitUntil { fake.isWaiting("a") })
        fake.answer("a", .success([match("a.ts", 1), match("a.ts", 2)]))
        #expect(await waitUntil { panel.rows.count == 2 })
        let editor = panel.field.currentEditor() as! NSTextView
        let none = NSRange(location: NSNotFound, length: 0)
        editor.selectAll(nil)
        editor.setMarkedText("đuong", selectedRange: NSRange(location: 5, length: 0), replacementRange: none)
        for command in [down, enter, #selector(NSResponder.cancelOperation(_:))] {
            #expect(!panel.field.control(panel.field, textView: editor, doCommandBy: command))
        }
        await pump(0.4)
        #expect(fake.asked.count == 1 && panel.table.selectedRow == 0 && opened == 0 && panel.isOpen)
        editor.insertText("đường", replacementRange: none)
        #expect(await waitUntil { fake.isWaiting("đường") })
    }

    @Test func composedTextThatIsAcceptedAsItIsStartsTheSearch() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        let editor = panel.field.currentEditor() as! NSTextView
        editor.setMarkedText("việt", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.unmarkText()
        #expect(await waitUntil(3) { fake.isWaiting("việt") })
    }

    @Test func resultsThatComeWhileComposingWaitForItsEnd() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        type("a", panel)
        #expect(await waitUntil { fake.isWaiting("a") })
        fake.answer("a", .success([match("old.ts", 1)]))
        #expect(await waitUntil { panel.rows.count == 1 })
        let none = NSRange(location: NSNotFound, length: 0)
        let editor = panel.field.currentEditor() as! NSTextView

        // Composing begins while a search runs, its answer comes, and the composition is given up.
        type("b", panel)
        #expect(await waitUntil { fake.isWaiting("b") })
        editor.setMarkedText("đ", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        fake.answer("b", .success([match("new.ts", 1), match("new.ts", 2)]))
        await pump(0.1)
        #expect(panel.rows.first == .match(match("old.ts", 1)))
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        #expect(await waitUntil { panel.rows.first == .match(match("new.ts", 1)) } && panel.field.stringValue == "b")
        #expect(panel.state == .found(count: 2, files: 1, hasMore: false) && fake.asked.count == 2)

        // With another text at the end the held answer is out of date.
        type("c", panel)
        #expect(await waitUntil { fake.isWaiting("c") })
        editor.setMarkedText("ơ", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        fake.answer("c", .success([match("c.ts", 1)]))
        await pump(0.1)
        editor.insertText("ơ", replacementRange: none)
        #expect(panel.state == .searching && panel.rows.first == .match(match("new.ts", 1)))
        #expect(await waitUntil { fake.isWaiting("cơ") })

        // Composing that is given up does not disturb a search that still runs.
        editor.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        fake.answer("cơ", .success([match("d.ts", 1)]))
        #expect(await waitUntil { panel.rows.first == .match(match("d.ts", 1)) } && fake.asked.count == 4)
    }

    @Test func closingEndsTheSearchAndReopeningKeepsTheText() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        let host = window.contentView!
        type("needle", panel)
        panel.close(restoringFocus: true)
        #expect(!panel.isOpen && !panel.isSearching && panel.rows.isEmpty)
        await pump(0.4)
        #expect(fake.asked.isEmpty)
        panel.open(over: host)
        #expect(panel.field.stringValue == "needle" && panel.field.currentEditor()?.selectedRange == NSRange(location: 0, length: 6))
        #expect(await waitUntil { fake.isWaiting("needle") })
    }

    @Test func itFitsTheNarrowestPane() {
        let (panel, _, window) = panel(width: 300)
        defer { window.close() }
        window.contentView!.layoutSubtreeIfNeeded()
        #expect(panel.frame.minX >= 16 && panel.frame.maxX <= 284 && panel.frame.width > 200)
        #expect(abs(panel.frame.midX - 150) < 1)
        let (wide, _, other) = self.panel(width: 1200)
        defer { other.close() }
        other.contentView!.layoutSubtreeIfNeeded()
        #expect(wide.frame.size == NSSize(width: 980, height: 568))
        let list = wide.table.enclosingScrollView!
        #expect(list.frame.width > 970 && abs(list.frame.height / list.superview!.frame.height - 0.45) < 0.02)
    }

    @Test func theChoicesNarrowTheSearch() async {
        let (panel, fake, window) = panel()
        defer { window.close() }
        panel.openFolder = { "src/ui" }
        panel.findFiles = { _ in ["src/needle.ts", "docs/needle.md", "needle/other.ts"] }
        type("Needle", panel)
        #expect(await waitUntil { fake.isWaiting("Needle") })
        fake.answer("Needle", .success([match("a.ts", 1)]))
        // Case does not count until it is asked for; files are found by their name.
        #expect(await waitUntil { panel.rows == [.file("src/needle.ts"), .file("docs/needle.md"), .match(match("a.ts", 1))] })
        #expect(fake.options == [SearchOptions()])
        var opened: [String] = []
        panel.onOpenFile = { opened.append($0) }
        press(down, panel)
        press(enter, panel)
        #expect(opened == ["docs/needle.md"])

        func option(_ code: UInt16) -> Bool {
            window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                               characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code)!)
        }
        #expect(!option(0))
        for button in [panel.caseButton, panel.wordsButton, panel.regexButton] {
            button.state = .on
            VibeDiffTests.click(button)
        }
        panel.maskBox.state = .on
        VibeDiffTests.click(panel.maskBox)
        #expect(panel.maskField.currentEditor() != nil)
        panel.maskField.stringValue = "*.ts"
        panel.scopeControl.selectedSegment = 1
        _ = panel.scopeControl.sendAction(panel.scopeControl.action, to: panel.scopeControl.target)
        #expect(await waitUntil { fake.options.count == 2 })
        var wanted = SearchOptions()
        (wanted.matchesCase, wanted.wholeWords, wanted.isRegex, wanted.mask, wanted.folder) = (true, true, true, "*.ts", "src/ui")
        #expect(fake.options.last == wanted && panel.isOpen)
    }

    @Test func theExcerptShowsAndMarksTheMatch() {
        let query = SearchQuery("key")
        func marked(_ text: NSAttributedString) -> [String] {
            var found: [String] = []
            text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                if value != nil { found.append(text.attributedSubstring(from: range).string) }
            }
            return found
        }
        let plain = SearchPanel.excerpt(of: "\t\tlet\tKey = 👍key", for: query, columns: 80)
        #expect(plain.string == "let Key = 👍key" && marked(plain) == ["Key", "key"])
        let long = "  " + String(repeating: "ế", count: 60) + "key end"
        #expect(SearchPanel.excerpt(of: long, for: query, columns: 63).string == long.dropFirst(2))
        let far = SearchPanel.excerpt(of: long, for: query, columns: 62)
        #expect(far.string == "\u{2026}" + String(repeating: "ế", count: 31) + "key end" && marked(far) == ["key"])
    }

    @Test func theExcerptHasTheColorsOfItsFile() {
        func color(_ word: String, _ text: NSAttributedString) -> NSColor? {
            text.attribute(.foregroundColor, at: (text.string as NSString).range(of: word).location, effectiveRange: nil) as? NSColor
        }
        let line = "\t\tconst key = \"tea\"", spans = ExcerptColors.spans(ofLine: line, path: "a.ts")
        let text = SearchPanel.excerpt(of: line, spans, for: SearchQuery("key"), columns: 80)
        #expect(color("const", text) == Theme.color(for: .keyword) && color("tea", text) == Theme.color(for: .string) && color("key", text) == Theme.text)
        // Also when the start of the line is left out.
        let long = "const " + String(repeating: "x", count: 80) + " = key(\"tea\")"
        let cut = SearchPanel.excerpt(of: long, ExcerptColors.spans(ofLine: long, path: "a.ts"), for: SearchQuery("key"), columns: 40)
        #expect(cut.string.hasPrefix("\u{2026}") && color("\"tea\"", cut) == Theme.color(for: .string) && color("xxx", cut) == Theme.text)
    }

    @Test func spacesWithCombiningMarksKeepTheirLength() {
        func marked(_ line: String, _ typed: String) -> [String] {
            let text = SearchPanel.excerpt(of: line, for: SearchQuery(typed), columns: 80)
            #expect(text.length == line.utf16.count)
            var found: [String] = []
            text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                if value != nil { found.append(text.attributedSubstring(from: range).string) }
            }
            return found
        }
        #expect(marked("x \u{301} needle", "needle") == ["needle"])
        #expect(marked("x \u{301} needle \u{FE0F}\t\u{200D} needle", "needle") == ["needle", "needle"])
        #expect(marked("a\tb\u{3000}c \u{20E3}end", "end") == ["end"])
    }

    // MARK: In a project window

    private func open(_ fixture: WindowFixture) async -> (ProjectWindowController, Keyboard) {
        fixture.makeRepo(changing: ["a.txt": [10], "b.txt": [20]])
        fixture.write("same.txt", (0..<200).map { "same \($0)\n" }.joined())
        fixture.git(["add", "same.txt"])
        fixture.git(["commit", "-q", "-m", "more", "--", "same.txt"])
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.model.files.count == 2 && !controller.code.codeView.rows.isEmpty })
        return (controller, Keyboard(controller))
    }

    @Test func theFileIsShownAroundTheLine() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture)
        controller.openFile("a.txt", line: nil)
        #expect(await waitUntil { controller.model.selection?.path == "a.txt" && controller.code.isShowingCode })
        await search("same 15", controller, keyboard)
        let panel = controller.searchPanel
        #expect(panel.rows.count == 11)
        let code = try #require(panel.preview?.code)
        #expect(await waitUntil { code.codeView.markedLine?.line == 15 && code.codeView.rows.count == 200 })
        keyboard.arrowDown()
        #expect(await waitUntil { code.codeView.markedLine?.line == 150 && code.codeView.visibleRowRange.contains(150) })
        // Only looked at: the window still shows what it did.
        #expect(controller.model.selection?.path == "a.txt")
        await search("same.txt", controller, keyboard)
        #expect(await waitUntil { panel.rows.first == .file("same.txt") })
        keyboard.enter()
        #expect(await waitUntil { controller.model.selection?.path == "same.txt" } && !panel.isOpen && panel.preview == nil)
    }

    private func search(_ text: String, _ controller: ProjectWindowController, _ keyboard: Keyboard) async {
        keyboard.searchProject()
        keyboard.type(text)
        #expect(await waitUntil { if case .found = controller.searchPanel.state { true } else { false } })
    }

    @Test func enterOpensAnUnchangedFileAtTheLine() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture)
        await search("same 150", controller, keyboard)
        keyboard.enter()
        #expect(!controller.searchPanel.isOpen && controller.window?.firstResponder === controller.code.codeView)
        let view = controller.code.codeView
        #expect(await waitUntil { view.markedLine == CodeView.LineKey(side: .new, line: 150) })
        #expect(view.mode == .full && view.rows.count == 200 && controller.modeControl.selected == .full)
        #expect(abs(Double(150) + 0.5 - (view.topRow + view.visibleRowCount / 2)) < 0.01)
        #expect(controller.code.headerPath == "same.txt" && controller.code.headerCounts.string.isEmpty)
        let table = descendants(of: controller.changes.view)[0]
        #expect(table.selectedRow == -1 && controller.model.files.count == 2)
        #expect(WindowLayoutStore(storage: fixture.storage).diffMode == .unified)

        // Another line of the same file, then a file of the list by key: the remembered mode is back.
        controller.model.open(path: "same.txt", line: 20)
        #expect(view.markedLine?.line == 19 && view.visibleRowRange.contains(19))
        keyboard.optionDown()
        #expect(await waitUntil { controller.model.selection?.path == "a.txt" && view.mode == .unified && view.markedChange != nil })
        #expect(view.markedLine == nil && controller.modeControl.selected == .unified)
        controller.model.open(path: "same.txt", line: 20)
        #expect(await waitUntil { view.markedLine != nil })
        keyboard.optionUp()
        #expect(await waitUntil { controller.model.selection?.path == "b.txt" && view.markedChange != nil })
        for (key, path) in [("]", "a.txt"), ("[", "b.txt")] {
            controller.model.open(path: "same.txt", line: 1)
            #expect(await waitUntil { view.markedLine != nil })
            keyboard.press(key, code: 30, .command)
            #expect(await waitUntil { controller.model.selection?.path == path && view.mode == .unified })
        }
    }

    @Test func aChangedFileOpensInFullModeUntilItIsChosenAgain() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, _) = await open(fixture)
        let view = controller.code.codeView
        let table = descendants(of: controller.changes.view)[0]
        controller.model.open(path: "b.txt", line: 50)
        #expect(await waitUntil { view.markedLine?.line == 49 && view.mode == .full })
        #expect(table.selectedRow == 1 && view.rows.count == 60)
        // The row is selected already, so only the click tells that the file was chosen.
        controller.model.selection = controller.model.files[1]
        #expect(view.mode == .unified && view.markedLine == nil && view.rows.count < 60)
        // A mode picked by hand during a visit is a choice.
        controller.model.open(path: "a.txt", line: 50)
        #expect(await waitUntil { view.markedLine?.line == 49 })
        click(controller.modeControl.buttons[1])
        #expect(view.mode == .split && WindowLayoutStore(storage: fixture.storage).diffMode == .split && view.markedLine?.line == 49)
        controller.model.selection = controller.model.files[1]
        #expect(await waitUntil { controller.model.loaded != nil && view.diff != nil } && view.mode == .split)
    }

    @Test func anOpenedFileFollowsEditsAndItsEnd() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, _) = await open(fixture)
        let view = controller.code.codeView
        controller.model.open(path: "same.txt", line: 150)
        #expect(await waitUntil { view.markedLine != nil })
        let top = view.topRow
        fixture.write("same.txt", "new line\n" + (0..<200).map { "same \($0)\n" }.joined())
        #expect(await waitUntil { view.rows.count == 201 && controller.model.selection?.status == .modified })
        #expect(view.markedLine?.line == 150 && abs(view.topRow - top - 1) < 0.01 && view.mode == .full)
        #expect(descendants(of: controller.changes.view)[0].selectedRow > 0)
        fixture.git(["checkout", "-q", "--", "same.txt"])
        #expect(await waitUntil { view.rows.count == 200 && controller.model.selection?.status == .unchanged })
        #expect(view.markedLine?.line == 149 && view.mode == .full && descendants(of: controller.changes.view)[0].selectedRow == -1)
        fixture.git(["rm", "-q", "same.txt"])
        fixture.git(["commit", "-q", "-m", "remove", "--", "same.txt"])
        #expect(await waitUntil { controller.code.message == "This file no longer exists." })
    }

    @Test func shortcutsWhileThePanelIsOpen() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.selectTerminal()
        let (controller, keyboard) = await open(fixture)
        keyboard.show(4)
        await search("changed", controller, keyboard)
        let panel = controller.searchPanel
        let selected = controller.model.selection
        // These would change the file behind the panel.
        keyboard.optionDown()
        keyboard.nextFile()
        #expect(controller.model.selection == selected && controller.code.codeView.markedChange == nil && panel.isOpen)
        keyboard.press("2", code: 19, [.control, .command])
        #expect(controller.code.mode == .split && panel.isOpen)
        keyboard.escape()
        #expect(!panel.isOpen && controller.terminal.hasFocus)

        // Find in file takes over, and Escape there leads back to the terminal, not to the closed panel.
        keyboard.searchProject()
        keyboard.find()
        #expect(!panel.isOpen && controller.code.isFindBarOpen)
        keyboard.searchProject()
        keyboard.escape()
        #expect(controller.code.findBar.field.currentEditor() != nil)
        keyboard.escape()
        #expect(controller.terminal.hasFocus)

        // Moving the focus to another pane closes the panel.
        keyboard.searchProject()
        keyboard.show(7)
        #expect(await waitUntil { !panel.isOpen } && controller.window?.firstResponder === controller.code.codeView)
    }

    @Test func closingTheWindowEndsTheSearch() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let (controller, keyboard) = await open(fixture)
        keyboard.searchProject()
        keyboard.type("same")
        #expect(controller.searchPanel.isSearching)
        controller.window?.close()
        #expect(!controller.searchPanel.isSearching && !controller.searchPanel.isOpen)
    }

    private func descendants(of view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { descendants(of: $0) }
    }
}
