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

    @Test func alignsTables() throws {
        let text = render(.text("| name | n |\n|---|---|\n| a | 12345 |\n| longer `cell` | **2** |", streaming: false))
        let rows = text.string.components(separatedBy: "\n").filter { $0.contains("\u{2502}") || $0.contains("\u{253C}") }
        #expect(rows.count == 4)
        #expect(Set(rows.map(\.count)).count == 1, "rows: \(rows)")
        let range = (text.string as NSString).range(of: rows[0])
        text.enumerateAttribute(.font, in: range) { value, _, _ in
            #expect((value as? NSFont)?.isFixedPitch == true)
        }
        #expect(text.string.contains("longer cell"))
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
        #expect(view.string.contains("\u{2502}"))
    }

    static let answers = [
        "# Kế hoạch\n\nĐường **đi** qua `src/a.ts`, rồi *kiểm tra*.\n\n- một\n- hai\n  1. con\n\n  tiếp của hai\n\nĐoạn sau danh sách.\n",
        "Look:\n\n```ts\nconst a = 1\n\nfunction f() {\n  return a\n}\n```\n\n| a | b |\n|---|---|\n| 1 | **2** |\n\n> quoted\n> more\n\n---\n\nDone.",
        "Start\n\n```js\nlet x = 1\n\nlet y = 2",
        "See [the docs][d] and [x](https://example.com).\n\nMore text.\n\n[d]: https://example.com/docs\n\nEnd.",
        "Text\n\n<!-- note\n\nstill a comment -->\n\nAfter.\n\n3. three\n4. four\n\n    indented code\n\nLast line.",
    ]

    /// Streams `answer` in pieces of 1 to 37 characters, applying each frame's update as the text view does.
    private func stream(_ answer: String, renderer: ChatRenderer) -> NSMutableAttributedString {
        let shown = NSMutableAttributedString()
        var text = ""
        var size = 1
        for character in answer {
            text.append(character)
            guard text.count % size == 0 else { continue }
            size = size % 37 + 1
            apply(ChatItem(id: 7, content: .text(text, streaming: true), isExpanded: false), renderer: renderer, to: shown)
        }
        apply(ChatItem(id: 7, content: .text(answer, streaming: false), isExpanded: false), renderer: renderer, to: shown)
        return shown
    }

    private func apply(_ item: ChatItem, renderer: ChatRenderer, to shown: NSMutableAttributedString) {
        if shown.length > 0, let part = renderer.update(item) {
            shown.replaceCharacters(in: NSRange(location: part.kept, length: shown.length - part.kept), with: part.text)
        } else {
            shown.setAttributedString(renderer.render(item))
        }
    }

    @Test func streamedAnswerEndsAsRenderedAtOnce() {
        for answer in Self.answers {
            let shown = stream(answer, renderer: ChatRenderer(root: root))
            let whole = ChatRenderer(root: root).render(ChatItem(id: 7, content: .text(answer, streaming: false), isExpanded: false))
            #expect(shown.string == whole.string, "\(answer.prefix(30))")
            #expect(shown.isEqual(to: whole), "\(answer.prefix(30))")
        }
    }

    @Test func eachFrameRendersOnlyTheOpenBlocks() {
        let renderer = ChatRenderer(root: root)
        var answer = ""
        for section in 0..<200 where answer.utf8.count < 50_000 {
            answer += "## Section \(section)\n\nA paragraph about part \(section) of the change, with `code` and **bold** words, "
                + String(repeating: "long enough to wrap a few times in the pane. ", count: 4) + "\n\n"
            answer += "- first point\n- second point\n- third point\n\n"
            answer += "```ts\n" + (0..<12).map { "export const value\($0) = compute(\($0), \"text\") // note" }.joined(separator: "\n") + "\n```\n\n"
            answer += "| file | lines |\n|---|---|\n| src/a\(section).ts | \(section) |\n\n"
        }
        let shown = NSMutableAttributedString()
        var times: [Duration] = []
        var text = ""
        let clock = ContinuousClock()
        for character in answer {
            text.append(character)
            guard text.utf8.count % 40 == 0 else { continue }
            let item = ChatItem(id: 7, content: .text(text, streaming: true), isExpanded: false)
            times.append(clock.measure { apply(item, renderer: renderer, to: shown) })
        }
        times.sort()
        let p95 = times[times.count * 95 / 100], worst = times.last ?? .zero
        print("Streaming \(answer.utf8.count) bytes in \(times.count) frames: median \(times[times.count / 2]), p95 \(p95), worst \(worst)")
        #expect(p95 < .milliseconds(8))
        #expect(worst < .milliseconds(16))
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
