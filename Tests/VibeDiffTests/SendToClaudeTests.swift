import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct SendToClaudeTests {
    private func opened() async throws -> ChatProbe {
        let probe = try ChatProbe("04_tool_permission_allowed")
        probe.fixture.makeRepo(changing: ["a.ts": [3], "src/b.ts": [20]])
        probe.controller.model.start()
        #expect(await waitUntil { probe.controller.model.files.count == 2 && probe.controller.code.isShowingCode && !probe.controller.code.isPreparing })
        return probe
    }

    private func show(_ path: String, _ probe: ChatProbe) async {
        probe.controller.openFile(path, line: nil)
        #expect(await waitUntil { probe.controller.code.headerPath == path && probe.controller.code.isShowingCode && !probe.controller.code.isPreparing })
    }

    private func titles(_ probe: ChatProbe) -> [String] { probe.chat.input.chips.shown.map(\.title) }

    /// Presses at the start of one row and lets go at the end of another.
    private func drag(_ view: CodeView, from first: Int, to last: Int) {
        func event(_ type: NSEvent.EventType, _ row: Int, _ x: CGFloat) -> NSEvent {
            let point = view.convert(NSPoint(x: x, y: (CGFloat(row) + 0.5) * view.lineHeight), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, first, view.textOrigin + 1))
        view.mouseDragged(with: event(.leftMouseDragged, last, view.textOrigin + 400))
        view.mouseUp(with: event(.leftMouseUp, last, view.textOrigin + 400))
    }

    @Test func theOpenFileGoesAlong() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("src/b.ts", probe)
        #expect(titles(probe) == ["src/b.ts"] && !probe.chat.input.chips.isHidden)
        probe.controller.showSidePane(nil)
        probe.send("What is this?")
        #expect(await waitUntil { probe.userMessages.count == 1 })
        #expect(probe.userMessages[0].hasPrefix("What is this?\n\n<ide_opened_file>") && probe.userMessages[0].contains(" src/b.ts "))
        #expect(await waitUntil { probe.text.hasPrefix("What is this?\nsrc/b.ts\n") })
        #expect(probe.chat.session.firstMessage == "What is this?")
        // It stays for the next message, and follows the window, also in another chat.
        #expect(titles(probe) == ["src/b.ts"])
        let other = probe.controller.rightPane.newChat()
        await show("a.ts", probe)
        #expect(other.input.chips.shown.map(\.title) == ["a.ts"])
    }

    @Test func removedItStaysAwayUntilAnotherFile() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        probe.chat.input.chips.onRemove(probe.chat.input.chips.shown[0])
        #expect(titles(probe).isEmpty && probe.chat.input.chips.isHidden)
        probe.controller.showSidePane(nil)
        probe.send("Hello")
        #expect(await waitUntil { probe.userMessages == ["Hello"] })
        await show("src/b.ts", probe)
        #expect(titles(probe) == ["src/b.ts"])
    }

    @Test func aCommandGoesAlone() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        probe.controller.showSidePane(nil)
        probe.send("/context now")
        #expect(await waitUntil { probe.userMessages == ["/context now"] })
        #expect(titles(probe).count == 1)
    }

    @Test func aSelectionIsSentFromTheEditor() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        let view = probe.controller.code.codeView, button = view.sendButton
        let row = try #require(view.rows.firstIndex { $0.newLine == 5 })
        #expect(button.isHidden)
        drag(view, from: row, to: row + 1)
        #expect(!button.isHidden && button.superview === view && view.visibleRect.contains(button.frame))
        #expect(button.frame.minY >= CGFloat(row + 2) * view.lineHeight)
        click(button)
        #expect(button.isHidden && probe.chat.hasFocus && titles(probe) == ["a.ts:6-7"])
        probe.send("Explain")
        #expect(await waitUntil { probe.userMessages.count == 1 })
        let text = probe.userMessages[0]
        #expect(text.contains("lines 6 to 7 of a.ts:\n" + view.selectedString + "\n</ide_selection>") && !text.contains("ide_opened_file"))
        // Only for that message.
        #expect(titles(probe) == ["a.ts"])
    }

    @Test func theButtonGoesWithTheSelection() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        let view = probe.controller.code.codeView
        drag(view, from: 1, to: 2)
        #expect(!view.sendButton.isHidden)
        probe.controller.code.focus()
        view.clearSelection()
        #expect(view.sendButton.isHidden)
        view.selectAll(nil)
        #expect(!view.sendButton.isHidden && view.visibleRect.contains(view.sendButton.frame))
        // The key does the same as the button; with the chat hidden it opens.
        probe.controller.split.sideItem.isCollapsed = true
        #expect(probe.keyboard.press("k", code: 40, [.command, .option]))
        #expect(!probe.controller.split.sideItem.isCollapsed && probe.chat.input.attachments.count == 1)
        await show("src/b.ts", probe)
        #expect(view.sendButton.isHidden && titles(probe) == ["src/b.ts", probe.chat.input.attachments[0].title])
    }

    @Test func filesAreAddedFromTheirMenu() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        await show("a.ts", probe)
        let list = probe.controller.changes.list, input = probe.chat.input
        probe.controller.split.sideItem.isCollapsed = true
        probe.controller.showChanges(nil)
        func add(_ path: String) throws {
            let item = try #require(list.onMenu(TreeRow(id: path, name: path))?.items.first { $0.title == "Add to Claude" })
            (item.representedObject as? MenuAction)?.choose(nil)
        }
        #expect(list.onMenu(TreeRow(id: "src/", name: "src", kind: .folder(isOpen: true)))?.items.first { $0.title == "Add to Claude" }?.isEnabled == false)
        try add("src/b.ts")
        try add("a.ts")
        try add("src/b.ts")
        // The open file is there once, and the list keeps the keyboard for the next one.
        #expect(titles(probe) == ["src/b.ts", "a.ts"] && input.attachments.count == 2)
        #expect(!probe.controller.split.sideItem.isCollapsed && !probe.chat.hasFocus)
        input.chips.onRemove(input.attachments[1])
        #expect(titles(probe) == ["src/b.ts"])
        try add("a.ts")
        probe.controller.showSidePane(nil)
        probe.send("Compare them")
        #expect(await waitUntil { probe.userMessages.count == 1 })
        #expect(probe.userMessages[0].contains("refers to the file src/b.ts.") && probe.userMessages[0].contains("refers to the file a.ts."))
        #expect(input.attachments.isEmpty)
    }

    @Test func manyChipsTakeMoreRows() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        let chips = probe.chat.input.chips
        probe.controller.window?.contentView?.layoutSubtreeIfNeeded()
        let one = chips.frame.height
        for index in 0..<12 { probe.chat.input.add(.file(path: "src/part\(index)/index.ts", isDeleted: false)) }
        probe.controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(one > 0 && chips.frame.height > 2 * one)
        #expect(chips.subviews.allSatisfy { chips.bounds.contains($0.frame) } && probe.chat.input.textView.enclosingScrollView!.frame.height > 0)
        for first in chips.subviews { for second in chips.subviews where first !== second { #expect(!first.frame.intersects(second.frame)) } }
    }

    private func png(_ width: Int, _ height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func sentContent(_ probe: ChatProbe) -> [[JSONValue]] {
        probe.received.filter { $0["type"]?.stringValue == "user" }.compactMap { $0["message"]?["content"]?.arrayValue }
    }

    @Test func picturesArePasted() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        let input = probe.chat.input, field = input.textView
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        field.pasteboard = board
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        probe.controller.showSidePane(nil)

        // A screenshot, then two files copied in Finder.
        board.clearContents()
        board.setData(png(40, 30), forType: .png)
        #expect(field.validateUserInterfaceItem(paste))
        field.paste(nil)
        let files = [folder.appendingPathComponent("a.png"), folder.appendingPathComponent("b.png")]
        for file in files { try png(20, 20).write(to: file) }
        board.clearContents()
        board.writeObjects(files as [NSURL])
        field.paste(nil)
        #expect(Array(titles(probe).suffix(3)) == ["Image 1", "a.png", "b.png"] && field.string.isEmpty)
        // Text is pasted as text, also when a picture of it comes along later.
        board.clearContents()
        board.declareTypes([.string, .png], owner: nil)
        board.setString("What is in these?", forType: .string)
        board.setData(png(10, 10), forType: .png)
        field.paste(nil)
        #expect(field.string == "What is in these?" && input.attachments.count == 3)
        // What is no picture adds nothing.
        board.clearContents()
        board.setData(Data("not a picture".utf8), forType: .png)
        field.paste(nil)
        #expect(input.attachments.count == 3)

        probe.keyboard.enter()
        #expect(await waitUntil { sentContent(probe).count == 1 })
        let content = sentContent(probe)[0]
        #expect(content.count == 4 && content.prefix(3).allSatisfy { $0["type"] == .string("image") })
        #expect(content[3]["text"]?.stringValue?.hasPrefix("What is in these?\n\n<ide_opened_file>") == true)
        #expect(input.attachments.isEmpty && titles(probe).count == 1)
        #expect(await waitUntil { probe.text.contains("Image 1 \u{00B7} a.png \u{00B7} b.png") })

        // Pictures alone can be sent, and numbering starts again.
        board.clearContents()
        board.setData(png(40, 30), forType: .png)
        field.paste(nil)
        #expect(titles(probe).last == "Image 1")
        probe.keyboard.enter()
        #expect(await waitUntil { sentContent(probe).count == 2 })
        #expect(sentContent(probe)[1].first?["type"] == .string("image") && probe.chat.session.firstMessage == "What is in these?")
    }

    @Test func aPictureChipShowsItAndStaysInItsRow() async throws {
        let probe = try await opened()
        defer { probe.tearDown() }
        let input = probe.chat.input
        input.addImages([(png(400, 200), nil), (png(100, 300), "tall.png")])
        probe.controller.window?.contentView?.layoutSubtreeIfNeeded()
        let chips = input.chips
        #expect(chips.subviews.count == 3 && chips.subviews.allSatisfy { chips.bounds.contains($0.frame) })
        #expect(chips.frame.height >= 24)
        let pictures = chips.subviews.flatMap { $0.subviews.flatMap(\.subviews) }.compactMap { $0 as? NSImageView }.filter { $0.frame.height == 24 }
        #expect(pictures.count == 2 && pictures.allSatisfy { $0.frame.width >= 12 && $0.frame.width <= 48 })
        input.chips.onRemove(input.attachments[0])
        #expect(titles(probe).suffix(1) == ["tall.png"])
    }

    @Test func oldAndNewLinesReadAsADiff() {
        let fixture = CodeFixture()
        fixture.show(CodeFixture.diff(count: 40, changed: [10]))
        let view = fixture.codeView
        let removed = view.rows.firstIndex(of: .removed(old: 10))!
        func select(_ first: Int, _ last: Int, offset: Int = 3) { view.setSelection(from: TextPosition(row: first, utf16Offset: 0), to: TextPosition(row: last, utf16Offset: offset)) }
        select(removed - 1, removed + 1)
        #expect(view.selectedCode == SelectedCode(lines: 10...11, isOld: false, text: "  line 9\n- line 10\n+ changed 10"))
        select(removed, removed, offset: 7)
        #expect(view.selectedCode == SelectedCode(lines: 11...11, isOld: true, text: "line 10"))
        // Up to the start of a line takes nothing of it.
        select(removed + 1, removed + 2, offset: 0)
        #expect(view.selectedCode?.lines == 11...11)
        select(0, 1)
        #expect(view.selectedCode?.text.hasPrefix("  \u{2026}\n") == true)
    }
}
