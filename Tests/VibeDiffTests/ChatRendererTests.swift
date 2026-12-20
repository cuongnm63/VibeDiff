import AppKit
import Testing
@testable import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct ChatRendererTests {
    private let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)

    private func render(_ content: ChatItemContent, expanded: Bool = false) -> NSAttributedString {
        ChatRenderer(root: root).render(ChatItem(id: 1, content: content, isExpanded: expanded))
    }

    private func attribute(_ key: NSAttributedString.Key, of word: String, in text: NSAttributedString) -> Any? {
        let range = (text.string as NSString).range(of: word)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(key, at: range.location, effectiveRange: nil)
    }

    private func links(in text: NSAttributedString) -> [String] {
        var found: [String] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let url = value as? URL { found.append(url.absoluteString) } else if let string = value as? String { found.append(string) }
        }
        return found
    }

    @Test func aMessageThatWasNotSentSaysSo() {
        let text = render(.notSent("hello")).string
        #expect(text.hasPrefix("hello"))
        #expect(text.contains("Not sent"))
    }

    @Test func colorsKnownLanguages() throws {
        let typescript = render(.text("Look:\n\n```ts\nconst a = 1\n```", streaming: false))
        #expect(attribute(.foregroundColor, of: "const", in: typescript) as? NSColor == Theme.keyword)
        let font = try #require(attribute(.font, of: "const", in: typescript) as? NSFont)
        #expect(font.isFixedPitch)
        #expect(!typescript.string.contains("```"))

        // A block still open while the answer streams stays plain; a closed one is colored at once.
        let open = render(.text("```ts\nconst a = 1", streaming: true))
        #expect(attribute(.foregroundColor, of: "const", in: open) as? NSColor == ChatTheme.text)
        let closed = render(.text("```ts\nconst a = 1\n```\n\nAnd then", streaming: true))
        #expect(attribute(.foregroundColor, of: "const", in: closed) as? NSColor == Theme.keyword)

        let python = render(.text("```python\ndef f():\n    return 1\n```", streaming: false))
        let range = (python.string as NSString).range(of: "def f():\n    return 1")
        #expect(range.location != NSNotFound)
        python.enumerateAttributes(in: range) { attributes, _, _ in
            #expect((attributes[.font] as? NSFont)?.isFixedPitch == true)
            #expect(attributes[.foregroundColor] as? NSColor == ChatTheme.text)
        }
    }

    @Test func tablesFitTheirColumnsIntoTheWidth() throws {
        let source = "| name | n |\n|---|---|\n| a | 12345 |\n| longer `cell` with many words in it | **2** |"
        func rows(_ width: CGFloat) -> [String] { ChatMarkdown.render(source, streaming: false, width: width).string.split(separator: "\n").map(String.init) }
        #expect(rows(.greatestFiniteMagnitude) == ["name\tn", "a\t12345", "longer cell with many words in it\t2"])
        // A cell that is too wide goes on below itself, not at the start of the row.
        let narrow = rows(220)
        #expect(narrow.count == 3 && narrow[1] == "a\t12345" && narrow[2].contains("\t2\u{2028}") && narrow[2].hasSuffix("\t"))
        let text = ChatMarkdown.render(source, streaming: false, width: 220), range = (text.string as NSString).range(of: "12345")
        let style = try #require(text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.tabStops.count == 1 && style.tabStops[0].location < 220 && style.tabStops[0].location > 100)
        #expect((attribute(.chatDecoration, of: "12345", in: text) as? ChatDecoration)?.rowWidth.map { $0 <= 210 } == true)
        // The narrow columns keep their width.
        #expect(ChatMarkdown.fit([30, 300, 500], into: 330) == [30, 150, 150] && ChatMarkdown.fit([30, 40], into: 100) == [30, 40])
    }

    @Test func whatStandsOut() throws {
        let text = render(.text("Run `npm ci` for **all**.\n\n```sh\nnpm ci # now\n```\n\n```diff\n- a\n+ b\n  c\n```\n\n```yaml\nname: shop\n```", streaming: false))
        #expect(attribute(.foregroundColor, of: "npm ci", in: text) as? NSColor == ChatTheme.inlineCode && attribute(.chatInlineCode, of: "npm ci", in: text) != nil)
        #expect(attribute(.chatDecoration, of: "Run", in: text) != nil && attribute(.foregroundColor, of: "all", in: text) as? NSColor == ChatTheme.strongText)
        #expect(attribute(.foregroundColor, of: "# now", in: text) as? NSColor == Theme.comment)
        #expect(attribute(.foregroundColor, of: "- a", in: text) as? NSColor == ChatTheme.removed && attribute(.foregroundColor, of: "+ b", in: text) as? NSColor == ChatTheme.added)
        #expect(attribute(.foregroundColor, of: "name", in: text) as? NSColor == Theme.property)
        // A box of three lines: its ends are round.
        let lines = ["- a", "+ b", "  c"].map { attribute(.chatDecoration, of: $0, in: text) as? ChatDecoration }
        #expect(lines.map { $0?.isFirst } == [true, false, false] && lines.map { $0?.isLast } == [false, false, true] && lines.allSatisfy { $0?.fill == .code })
    }

    @Test func anEditShowsWhatItChanged() {
        func call(_ name: String, _ input: [String: JSONValue], _ status: ToolStatus = .succeeded) -> NSAttributedString {
            render(.tools([ToolCall(id: "t", name: name, input: .object(input), status: status, result: "It says so", details: nil, children: [])]), expanded: true)
        }
        let edit: [String: JSONValue] = ["file_path": .string("/tmp/project/a.ts"), "old_string": .string("a {\n  one\n}"), "new_string": .string("a {\n  two\n  three\n}")]
        let text = call("Edit", edit)
        #expect(text.string.contains("  a {\n-   one\n+   two\n+   three\n  }") && !text.string.contains("It says so") && !text.string.contains("old_string"))
        #expect(attribute(.foregroundColor, of: "-   one", in: text) as? NSColor == ChatTheme.removed)
        #expect(call("Edit", edit, .failed).string.contains("It says so"))
        let write = call("Write", ["file_path": .string("/tmp/project/b.ts"), "content": .string("const b = 1\n")])
        #expect(attribute(.foregroundColor, of: "const", in: write) as? NSColor == Theme.keyword)
        // An old conversation keeps only the path.
        #expect(call("Edit", ["file_path": .string("/tmp/project/a.ts")]).string.contains("\"file_path\""))
    }

    @Test func theCodeBelowThePointerCanBeCopied() throws {
        let (view, window) = Self.chatView()
        defer { window.close() }
        var transcript = ChatTranscript(root: root)
        let changes = transcript.add(.text("Look:\n\n```ts\nconst a = 1\n\nconst b = 2\n```\n\nAfter.", streaming: false))
        view.apply(changes, from: transcript, renderer: ChatRenderer(root: root))
        view.layoutSubtreeIfNeeded()
        let layout = try #require(view.textLayoutManager), content = try #require(layout.textContentManager)
        layout.ensureLayout(for: layout.documentRange)
        func middle(of word: String) throws -> NSPoint {
            let range = (view.string as NSString).range(of: word), start = try #require(content.location(content.documentRange.location, offsetBy: range.location))
            let frame = try #require(layout.textLayoutFragment(for: start)).layoutFragmentFrame
            return NSPoint(x: frame.minX + view.textContainerOrigin.x + 10, y: frame.midY + view.textContainerOrigin.y)
        }
        view.pointerMoved(to: try middle(of: "After"))
        #expect(view.copyButton == nil)
        view.pointerMoved(to: try middle(of: "const b"))
        let button = try #require(view.copyButton)
        #expect(button.frame.midY < (try middle(of: "const b")).y && button.frame.maxX <= view.bounds.maxX)
        click(button)
        #expect(NSPasteboard.general.string(forType: .string) == "const a = 1\n\nconst b = 2" && button.toolTip == "Copied")
        view.pointerMoved(to: try middle(of: "Look"))
        #expect(view.copyButton == nil)
    }

    @Test func opensOnlyWebLinks() {
        let markdown = "[a](http://example.com) [b](https://example.com/x) [c](mailto:someone@example.com) "
            + "[d](file:///etc/passwd) [e](javascript:x) [f](vibediff-chat://open?path=../../etc) [t](vibediff-chat://toggle/1) "
            + "[g](data:text/html,hi)"
        let text = render(.text(markdown, streaming: false))
        #expect(links(in: text) == ["http://example.com", "https://example.com/x", "mailto:someone@example.com"])
        for word in ["d", "e", "f", "t", "g"] {
            let range = (text.string as NSString).range(of: " \(word)")
            #expect(text.attribute(.link, at: range.location + 1, effectiveRange: nil) == nil)
        }

        let image = render(.text("![a cat](https://example.com/c.png)", streaming: false))
        #expect(image.string == "a cat\n")
        #expect(links(in: image).isEmpty)
        var hasAttachment = false
        image.enumerateAttribute(.attachment, in: NSRange(location: 0, length: image.length)) { value, _, _ in
            if value != nil { hasAttachment = true }
        }
        #expect(!hasAttachment)
    }

    @Test func toolLineLinksTheFile() {
        func line(_ path: String) -> NSAttributedString {
            render(.tools([ToolCall(id: "t", name: "Edit", input: .object(["file_path": .string(path)]), status: .succeeded,
                                    result: nil, details: nil, children: [])]))
        }
        let inside = line("/tmp/project/src/a.ts")
        #expect(links(in: inside).contains("vibediff-chat://open?path=src/a.ts"))
        #expect(attribute(.link, of: "src/a.ts", in: inside) != nil)
        let outside = line("/etc/hosts")
        #expect(outside.string.contains("Edit /etc/hosts"))
        #expect(links(in: outside).allSatisfy { !$0.hasPrefix("vibediff-chat://open") })
        // Bash commands never link a file.
        let bash = render(.tools([ToolCall(id: "b", name: "Bash", input: .object(["command": .string("cat src/a.ts")]),
                                           status: .succeeded, result: nil, details: nil, children: [])]))
        #expect(links(in: bash).allSatisfy { !$0.hasPrefix("vibediff-chat://open") })
    }

    @Test func expandedToolLineShowsInputAndResult() {
        let call = ToolCall(id: "t", name: "Bash", input: .object(["command": .string("ls -la\npwd")]), status: .succeeded,
                            result: "total 0\nREADME.md", details: nil, children: [])
        let closed = render(.tools([call]))
        #expect(closed.string.contains("Bash: ls -la"))
        #expect(!closed.string.contains("README.md"))
        let open = render(.tools([call]), expanded: true)
        #expect(open.string.contains("ls -la\npwd"))
        #expect(open.string.contains("total 0\nREADME.md"))
    }

    @Test func callsInARowAreOneLine() {
        func call(_ id: String, _ name: String, _ input: [String: JSONValue], _ status: ToolStatus = .succeeded, isExpanded: Bool = false) -> ToolCall {
            ToolCall(id: id, name: name, input: .object(input), status: status, result: "result of \(id)", details: nil, children: [], isExpanded: isExpanded)
        }
        let test = call("t", "Bash", ["command": .string("npm test -- --all"), "description": .string("Run the tests")]), edit = call("e", "Edit", ["file_path": .string("/tmp/project/a.ts"), "old_string": .string("x"), "new_string": .string("y")])
        let closed = render(.tools([test, edit]))
        #expect(closed.string == "\u{2713} Ran 1 command, edited 1 file  \u{203A}\n" && links(in: closed) == ["vibediff-chat://toggle/1"])
        // Opened, only the titles; each shows all of itself on a click of its own.
        let open = render(.tools([test, edit]), expanded: true)
        #expect(open.string.components(separatedBy: "\n").count == 4 && open.string.contains("Run the tests") && !open.string.contains("npm test") && !open.string.contains("result of"))
        #expect(links(in: open).contains("vibediff-chat://call?id=t") && links(in: open).contains("vibediff-chat://open?path=a.ts"))
        var opened = test
        opened.isExpanded = true
        let full = render(.tools([opened, edit]), expanded: true)
        #expect(full.string.contains("npm test -- --all") && full.string.contains("result of t") && !full.string.contains("- x"))
        #expect(render(.tools([test, call("f", "Bash", ["command": .string("ls")], .failed)])).string.contains("1 failed"))
        #expect(render(.tools([test, call("r", "Bash", ["command": .string("npm run lint")], .running)])).string.hasPrefix("\u{25CB} Running 2 commands  \u{00B7}  Bash: npm run lint"))
        #expect(ChatLink(ChatLink.url(.toggleCall(id: "toolu_1&a=b"))) == .toggleCall(id: "toolu_1&a=b"))
    }

    @Test func expandedAgentLineShowsItsOwnMessages() {
        let child = ChatItem(id: 9, content: .tools([ToolCall(id: "c", name: "Read", input: .object(["file_path": .string("/tmp/project/b.ts")]),
                                                              status: .succeeded, result: "x", details: nil, children: [])]), isExpanded: false)
        let note = ChatItem(id: 10, content: .text("Found it", streaming: false), isExpanded: false)
        let agent = ToolCall(id: "a", name: "Agent", input: .object(["description": .string("Look around")]), status: .succeeded,
                             result: "Done looking", details: nil, children: [child, note])
        let open = render(.tools([agent]), expanded: true)
        #expect(open.string.contains("Agent: Look around"))
        #expect(open.string.contains("Read b.ts"))
        #expect(open.string.contains("Found it"))
        #expect(links(in: open).contains("vibediff-chat://toggle/9"))
    }

    @Test func bubbleSitsOnTheRightWithLeftAlignedText() throws {
        let renderer = ChatRenderer(root: root)
        renderer.width = 400
        let short = renderer.render(ChatItem(id: 1, content: .user("hi\nthere", queued: false), isExpanded: false))
        let style = try #require(short.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.alignment == .natural)
        let decoration = try #require(short.attribute(.chatDecoration, at: 0, effectiveRange: nil) as? ChatDecoration)
        guard case .bubble(let width) = decoration.fill else {
            Issue.record("no bubble")
            return
        }
        // The text's left edge plus its width ends at the right padding of the container.
        let pad = ChatLayoutFragment.bubblePadding, line = ChatLayoutFragment.linePadding
        #expect(abs(line + style.headIndent + width + pad + line - 400) < 0.5)
        let second = try #require(short.attribute(.paragraphStyle, at: 3, effectiveRange: nil) as? NSParagraphStyle)
        #expect(second.headIndent == style.headIndent)

        let long = renderer.render(ChatItem(id: 2, content: .user(String(repeating: "word ", count: 200), queued: false), isExpanded: false))
        let wide = try #require(long.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(wide.headIndent == 40 + pad)
    }

    @Test func userBubbleAndCodeUseTheirBackgrounds() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let (view, window) = Self.chatView()
            defer { window.close() }
            let appearance = try #require(NSAppearance(named: name))
            window.appearance = appearance
            var transcript = ChatTranscript(root: root)
            var changes = transcript.addUser("Hello there", queued: false)
            changes += transcript.add(.text("Some code:\n\n```\nlet a = 1\n```\n\nAfter.", streaming: false))
            view.apply(changes, from: transcript, renderer: ChatRenderer(root: root))
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.visibleRect))
            view.cacheDisplay(in: view.visibleRect, to: rep)
            let scale = CGFloat(rep.pixelsWide) / view.visibleRect.width

            var fills: [(ChatDecoration.Fill, CGPoint)] = []
            let manager = try #require(view.textLayoutManager)
            manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
                if let chat = fragment as? ChatLayoutFragment, let fill = chat.decoration.fill, let rect = chat.fillRect {
                    let origin = fragment.layoutFragmentFrame.origin
                    fills.append((fill, CGPoint(x: view.textContainerOrigin.x + origin.x + rect.minX + 3,
                                                y: view.textContainerOrigin.y + origin.y + rect.midY)))
                }
                return true
            }
            #expect(fills.contains { if case .bubble = $0.0 { true } else { false } })
            #expect(fills.contains { $0.0 == .code })

            // A translucent fill is compared as it looks over the pane.
            func rgb(_ color: NSColor) -> [CGFloat] {
                var result: [CGFloat] = []
                appearance.performAsCurrentDrawingAppearance {
                    let c = color.usingColorSpace(.sRGB)!
                    let base = ChatTheme.background.usingColorSpace(.sRGB)!
                    let a = c.alphaComponent
                    result = [c.redComponent * a + base.redComponent * (1 - a), c.greenComponent * a + base.greenComponent * (1 - a),
                              c.blueComponent * a + base.blueComponent * (1 - a)]
                }
                return result
            }
            func distance(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
            func pixel(_ point: CGPoint) throws -> [CGFloat] {
                let color = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
                return [color.redComponent, color.greenComponent, color.blueComponent]
            }
            // The empty pane below the text, from the same render: the render shifts dark tones, so the theme value is no reference.
            let pane = try pixel(CGPoint(x: 6, y: view.visibleRect.maxY - 6))
            #expect(distance(pane, rgb(ChatTheme.background)) < 0.07)
            for (fill, point) in fills {
                let seen = try pixel(point)
                let expected = rgb(fill == .code ? ChatTheme.codeBackground : ChatTheme.bubble)
                #expect(distance(seen, expected) < 0.07, "\(name.rawValue) \(fill): \(seen) instead of \(expected)")
                #expect(distance(seen, pane) > 0.025, "\(name.rawValue) \(fill): \(seen) as the pane \(pane)")
            }
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func secondaryTextIsReadableOnCode(_ name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        var ratio: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            func channels(_ color: NSColor) -> [CGFloat] {
                let c = color.usingColorSpace(.sRGB)!
                return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
            }
            let pane = channels(ChatTheme.background), fill = channels(ChatTheme.codeBackground)
            let code = (0..<3).map { fill[$0] * fill[3] + pane[$0] * (1 - fill[3]) }
            func luminance(_ c: [CGFloat]) -> CGFloat {
                let linear = c.prefix(3).map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
                return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
            }
            let a = luminance(channels(ChatTheme.secondaryText)), b = luminance(code)
            ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        #expect(ratio >= 4.5, "\(name.rawValue): \(ratio)")
    }

    @Test func selectionKeepsTheTextColors() {
        let (view, window) = Self.chatView()
        defer { window.close() }
        #expect(view.selectedTextAttributes[.foregroundColor] == nil)
        #expect(view.selectedTextAttributes[.backgroundColor] != nil)
    }

    @Test func staysOnTextKit2AfterATableAndAWidthChange() {
        let (view, window) = Self.chatView()
        defer { window.close() }
        var transcript = ChatTranscript(root: root)
        let changes = transcript.add(.text("| a | b |\n|---|---|\n| 1 | 2 |\n\n```ts\nlet a = 1\n```", streaming: false))
        view.apply(changes, from: transcript, renderer: ChatRenderer(root: root))
        window.displayIfNeeded()
        #expect(view.textLayoutManager != nil)
        window.setContentSize(NSSize(width: 300, height: 400))
        view.frame.size.width = 300
        window.displayIfNeeded()
        #expect(view.textLayoutManager != nil)
        #expect(view.string.contains("a\tb\n1\t2\n"))
    }

    static let answers = [
        "# Kế hoạch\n\nĐường **đi** qua `src/a.ts`, rồi *kiểm tra*.\n\n- một\n- hai\n  1. con\n\n  tiếp của hai\n\nĐoạn sau danh sách.\n",
        "Look:\n\n```ts\nconst a = 1\n\nfunction f() {\n  return a\n}\n```\n\n| a | b |\n|---|---|\n| 1 | **2** |\n\n> quoted\n> more\n\n---\n\nDone.",
        "Start\n\n```js\nlet x = 1\n\nlet y = 2",
        "See [the docs][d] and [x](https://example.com).\n\nMore text.\n\n[d]: https://example.com/docs\n\nEnd.",
        "Text\n\n<!-- note\n\nstill a comment -->\n\nAfter.\n\n3. three\n4. four\n\n    indented code\n\nLast line.",
        // Found in review: a fence on a list marker's line, one inside an item closed without indent, definitions in containers.
        "1. ```bash\n   npm i\n   ```\n\nThen\n\n```\nout\n\nmore out\n```\n\nEnd\n",
        "- ```sh\n  Output\n  ```\nok\n\nall good\n```\n\nDone.",
        "- a\n  ```\n  x\n```\n\nb\n\nc\n",
        "See [x][d].\n\nMore\n\n> [d]: https://example.com\n\nEnd.\n",
        "See [x][d].\n\nMore\n\n- [d]: https://example.com\n\nEnd.\n",
    ]

    /// Applies each update to `shown` as the text view does, and takes the background results as they come.
    final class StreamDriver {
        let renderer: ChatRenderer
        let shown = NSMutableAttributedString()
        /// Main-thread time of every update applied, also those that background results bring.
        private(set) var durations: [Duration] = []
        /// The text shown after every update, in order.
        private(set) var history: [String] = []
        /// Applied right after the next background result, as a delta arriving just then.
        var nextAtReady: ChatItem?
        private var latest: ChatItem?

        init(_ renderer: ChatRenderer) {
            self.renderer = renderer
            renderer.onReady = { [weak self] _ in
                guard let self, let latest else { return }
                apply(latest)
                if let next = nextAtReady {
                    nextAtReady = nil
                    apply(next)
                }
            }
        }

        func apply(_ item: ChatItem) {
            let started = ContinuousClock.now
            defer {
                durations.append(.now - started)
                if history.last != shown.string { history.append(shown.string) }
            }
            latest = item
            switch shown.length > 0 ? renderer.update(item) : nil {
            case .unchanged?: break
            case .replace(let range, let text)?: shown.replaceCharacters(in: range, with: text)
            case nil: shown.setAttributedString(renderer.render(item))
            }
        }

        /// The final line, then the whole render it waits for.
        func complete(_ answer: String) async {
            apply(ChatItem(id: 7, content: .text(answer, streaming: false), isExpanded: false))
            _ = await waitUntil(60) { !self.renderer.isStreaming(7) }
        }
    }

    /// Streams `answer` in pieces of 1 to 37 characters.
    private func stream(_ answer: String, _ driver: StreamDriver) {
        var text = ""
        var size = 1
        for character in answer {
            text.append(character)
            guard text.count % size == 0 else { continue }
            size = size % 37 + 1
            driver.apply(ChatItem(id: 7, content: .text(text, streaming: true), isExpanded: false))
        }
        driver.apply(ChatItem(id: 7, content: .text(answer, streaming: true), isExpanded: false))
    }

    @Test func streamedAnswerMatchesARenderAtOnce() async {
        for answer in Self.answers {
            let driver = StreamDriver(ChatRenderer(root: root))
            stream(answer, driver)
            // Before the final line: as the whole text renders while streaming.
            #expect(driver.shown.isEqual(to: ChatMarkdown.render(answer, streaming: true)), "streaming: \(answer.prefix(30))")
            await driver.complete(answer)
            let whole = ChatRenderer(root: root).render(ChatItem(id: 7, content: .text(answer, streaming: false), isExpanded: false))
            #expect(driver.shown.string == whole.string, "\(answer.prefix(30))")
            #expect(driver.shown.isEqual(to: whole), "\(answer.prefix(30))")
        }
    }

    private func streaming(_ text: String) -> ChatItem {
        ChatItem(id: 7, content: .text(text, streaming: true), isExpanded: false)
    }

    @Test func aDefinitionFoundInTheBackgroundIsRenderedAgain() async {
        let driver = StreamDriver(ChatRenderer(root: root))
        let start = "Intro [x][d].\n\nfirst words\n\n"
        driver.apply(streaming(start))
        let full = start + String(repeating: "A long paragraph that goes on. ", count: 140) + "\n\n[d]: https://example.com\n\n"
        driver.apply(streaming(full))
        let expected = ChatMarkdown.render(full, streaming: true)
        #expect(await waitUntil(10) { driver.shown.isEqual(to: expected) })
    }

    @Test func shownTextNeverGoesBack() async {
        let paragraph = String(repeating: "A paragraph that is long enough. ", count: 46)
        let s0 = "Intro.\n\n"
        let s1 = s0 + paragraph + "\n\nmid one.\n\nmid two.\n\nnext"
        let s2 = s1 + "x"
        for s3 in [s2 + "y", s2 + "y para.\n\nnew", s2 + "y\n\n[d]: https://example.com\n\nnew"] {
            let driver = StreamDriver(ChatRenderer(root: root))
            driver.apply(streaming(s0))
            driver.apply(streaming(s1))
            driver.nextAtReady = streaming(s3)
            driver.apply(streaming(s2))
            let expected = ChatMarkdown.render(s3, streaming: true)
            #expect(await waitUntil(10) { driver.shown.isEqual(to: expected) }, "\(s3.suffix(12))")
            try? await Task.sleep(for: .milliseconds(300))
            #expect(driver.shown.isEqual(to: expected), "\(s3.suffix(12)) after it settled")
            // Each text shown continues the one before: its last line may grow, nothing goes away.
            for (before, after) in zip(driver.history, driver.history.dropFirst()) {
                let kept = before.hasSuffix("\n") ? String(before.dropLast()) : before
                #expect(after.hasPrefix(kept) || before.count <= 2, "went back: …\(kept.suffix(20).debugDescription) → …\(after.suffix(20).debugDescription)")
            }
        }
    }

    @Test func aWholeRenderBeforeTheBackgroundResultKeepsTheText() {
        let renderer = ChatRenderer(root: root)
        // The first paragraph is kept: a cut follows it.
        let shown = renderer.render(streaming("First paragraph.\n\nSecond paragraph.\n\nThird"))
        // Not a continuation of the shown text, and too long for the main thread: rendered in the background.
        let other = "Replaced " + String(repeating: "long text ", count: 400)
        #expect(renderer.render(streaming(other)).string == shown.string)
        // Nothing shown yet: the text itself, plain, until it is rendered.
        let fresh = ChatRenderer(root: root).render(streaming(other))
        #expect(fresh.string == other + "\n")
    }

    /// About 50 KB of each shape that streaming must handle.
    static func largeAnswers() -> [(String, String)] {
        func repeated(_ make: (Int) -> String) -> String {
            var text = ""
            var index = 0
            while text.utf8.count < 50_000 {
                text += make(index)
                index += 1
            }
            return text
        }
        let mixed = repeated { section in
            "## Section \(section)\n\nA paragraph about part \(section) of the change, with `code` and **bold** words, "
                + String(repeating: "long enough to wrap a few times in the pane. ", count: 4) + "\n\n"
                + "- first point\n- second point\n- third point\n\n"
                + "```ts\n" + (0..<12).map { "export const value\($0) = compute(\($0), \"text\") // note" }.joined(separator: "\n") + "\n```\n\n"
                + "| file | lines |\n|---|---|\n| src/a\(section).ts | \(section) |\n\n"
        }
        return [
            ("mixed", mixed),
            ("bullet list", repeated { "- item \($0) with some **text** and `code` that goes on for a while\n" }),
            ("numbered list", repeated { "\($0 + 1). item with some **text** and `code` that goes on for a while\n" }),
            ("first line <br>", "<br>\n\n" + mixed),
            ("definitions", repeated { "Point \($0) refers to [the note][n\($0)] and goes on for a while.\n\n[n\($0)]: https://example.com/\($0)\n\n" }),
            ("one code block", "```ts\n" + repeated { "export const value\($0) = compute(\($0), \"text\") // note\n" } + "```\n"),
            ("one table", "| file | lines | note |\n|---|---|---|\n" + repeated { "| src/a\($0).ts | \($0) | **changed** |\n" }),
            ("one paragraph", repeated { "word\($0) " }),
        ]
    }

    @Test func mainThreadWorkPerFrameStaysInBudget() async {
        // As the chat does when it opens.
        ChatMarkdown.prepare()
        // An app's main thread runs at this class; the test runner's does not unless asked.
        let runnerClass = qos_class_self()
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        defer { pthread_set_qos_class_self_np(runnerClass, 0) }
        var blocks: [Duration] = []
        // Loose in debug, beside the parallel suites, yet below a whole render (about 200 ms); release keeps the 8 ms budget.
        #if DEBUG
        let p95Allowed = Duration.milliseconds(30), worstAllowed = Duration.milliseconds(100)
        #else
        let p95Allowed = Duration.milliseconds(8), worstAllowed = Duration.milliseconds(8)
        #endif
        for (name, answer) in Self.largeAnswers() {
            blocks = []
            let renderer = ChatRenderer(root: root)
            renderer.onMainThreadBlock = { blocks.append($0) }
            let driver = StreamDriver(renderer)
            var text = ""
            var piece = 0
            for character in answer {
                text.append(character)
                piece += 1
                guard piece >= 200 else { continue }
                piece = 0
                driver.apply(ChatItem(id: 7, content: .text(text, streaming: true), isExpanded: false))
                // Room for background results, as between display frames.
                try? await Task.sleep(for: .milliseconds(4))
            }
            await driver.complete(answer)
            let times = driver.durations.sorted()
            let p95 = times[times.count * 95 / 100], worst = times.last ?? .zero
            let worstBlock = blocks.max() ?? .zero
            #expect(p95 < p95Allowed, "\(name)")
            #expect(worst < worstAllowed, "\(name)")
            #expect(worstBlock < worstAllowed, "\(name): taking in a background result")
            let whole = ChatMarkdown.render(answer, streaming: false)
            #expect(driver.shown.isEqual(to: whole), "\(name)")
        }
    }

    /// A streamed answer's earlier lines keep their layout: only the paragraphs that changed are put in again.
    @Test func streamingKeepsTheLayoutOfUnchangedLines() throws {
        let (view, window) = Self.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: root)
        var transcript = ChatTranscript(root: root)
        func stream(_ event: String) -> [ChatChange] {
            transcript.apply(IncomingMessage(line: Data(#"{"type":"stream_event","api_message_id":"m","event":\#(event)}"#.utf8)))
        }
        func delta(_ text: String) {
            let encoded = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
            let changes = stream(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\#(encoded)}}"#)
            view.apply(changes, from: transcript, renderer: renderer)
            window.displayIfNeeded()
        }
        view.apply(stream(#"{"type":"message_start","message":{"id":"m"}}"#) + stream(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#),
                   from: transcript, renderer: renderer)
        delta("Intro line.\n\n```ts\nconst first = 1;\nconst second = 2;\n")
        let layout = try #require(view.textLayoutManager)
        let content = try #require(layout.textContentManager)
        func fragment(_ text: String) throws -> NSTextLayoutFragment {
            let offset = (view.string as NSString).range(of: text).location
            let location = try #require(content.location(content.documentRange.location, offsetBy: offset))
            return try #require(layout.textLayoutFragment(for: location))
        }
        let intro = try fragment("Intro line.")
        let first = try fragment("const first")
        delta("const third = 3;\n")
        #expect(try fragment("Intro line.") === intro)
        #expect(try fragment("const first") === first)
        #expect(view.string.contains("const third = 3;"))
        delta("```\n\nDone.")
        let whole = renderer.render(try #require(transcript.items.last))
        let shown = try #require(view.textStorage).attributedSubstring(from: try #require(view.range(ofItem: transcript.items.last!.id)))
        #expect(shown.isEqual(to: whole))
    }

    /// Text checking runs over every edit of the text on another thread; over a long conversation it kept a core busy.
    @Test func theConversationIsNotCheckedAsTyping() {
        let (view, window) = Self.chatView()
        defer { window.close() }
        #expect(view.enabledTextCheckingTypes == 0)
        #expect(!view.isAutomaticTextReplacementEnabled)
        #expect(!view.isAutomaticSpellingCorrectionEnabled)
        #expect(!view.isContinuousSpellCheckingEnabled)
        #expect(!view.isGrammarCheckingEnabled)
        #expect(!view.isAutomaticLinkDetectionEnabled)
        #expect(!view.isAutomaticDataDetectionEnabled)
        #expect(!view.isAutomaticTextCompletionEnabled)
    }

    static func chatView() -> (ChatTextView, NSWindow) {
        let view = ChatTextView(usingTextLayoutManager: true)
        view.configure()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0.01
        let scroll = NSScrollView()
        scroll.documentView = view
        window.contentView = scroll
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 400)
        window.orderFrontRegardless()
        return (view, window)
    }
}
