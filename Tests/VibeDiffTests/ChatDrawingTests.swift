import AppKit
import Testing
@testable import VibeDiffCore
@testable import VibeDiff

/// What the chat draws, read back from a render of the text view.
@MainActor
struct ChatDrawingTests {
    private let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)

    /// A translucent fill made the layer commit rasterize the bubble for about 50 ms.
    @Test func backgroundsAreOpaque() {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                #expect(ChatTheme.bubble.cgColor.alpha == 1, "\(name)")
                #expect(ChatTheme.codeBackground.cgColor.alpha == 1, "\(name)")
            }
            let code = ChatMarkdown.render("Call `total` here.", streaming: false)
            let location = (code.string as NSString).range(of: "total").location
            let color = code.attribute(.backgroundColor, at: location, effectiveRange: nil) as? NSColor
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                #expect(color?.cgColor.alpha == 1, "\(name)")
            }
        }
    }

    /// Putting in a new item must not lay out or draw the one above it again.
    @Test func anItemPutInBelowLeavesTheOneAboveAlone() throws {
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: root)
        var transcript = ChatTranscript(root: root)
        view.apply(transcript.addUser("Please check why the totals drift after a refund.", queued: false), from: transcript, renderer: renderer)
        window.displayIfNeeded()
        let bubble = try fragment(in: view, containing: "Please check")
        let frame = bubble.layoutFragmentFrame
        view.apply(transcript.add(.text("The refund path rounds twice.", streaming: false)), from: transcript, renderer: renderer)
        window.displayIfNeeded()
        #expect(try fragment(in: view, containing: "Please check") === bubble)
        #expect(bubble.layoutFragmentFrame == frame)
        #expect(bubble.state == .layoutAvailable)
    }

    /// The mark at the end that keeps the last item's layout is not part of what can be selected or copied.
    @Test func selectingAllCopiesOnlyTheConversation() throws {
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: root)
        var transcript = ChatTranscript(root: root)
        view.apply(transcript.addUser("First message", queued: false), from: transcript, renderer: renderer)
        view.apply(transcript.add(.text("An answer.", streaming: false)), from: transcript, renderer: renderer)
        view.selectAll(nil)
        let selected = try #require(view.selectedRanges.first?.rangeValue)
        let shown = try #require(view.textStorage).attributedSubstring(from: selected).string
        #expect(shown.hasPrefix("First message"))
        #expect(shown.hasSuffix("An answer.\n"))
        PrivatePasteboard.install()
        NSPasteboard.general.clearContents()
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == shown)
    }

    /// Opaque backgrounds are drawn over the selection layer, so the chat draws a selection on them itself.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aSelectionShowsOnBubblesAndInlineCode(_ appearance: NSAppearance.Name) throws {
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        view.appearance = NSAppearance(named: appearance)
        let renderer = ChatRenderer(root: root)
        var transcript = ChatTranscript(root: root)
        view.apply(transcript.addUser("Bubble          words", queued: false), from: transcript, renderer: renderer)
        view.apply(transcript.add(.text("Some `code          span` here.", streaming: false)), from: transcript, renderer: renderer)
        let pane = try pixel(in: view, at: NSRange(location: (try #require(view.textStorage).string as NSString).range(of: "here").location, length: 1),
                             right: 80)
        for text in ["Bubble          words", "code          span"] {
            let string = try #require(view.textStorage).string as NSString
            let found = string.range(of: text)
            let spaces = NSRange(location: found.location + (text as NSString).range(of: " ").location, length: 10)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            let unselected = try pixel(in: view, at: spaces)
            view.setSelectedRange(spaces)
            let selected = try pixel(in: view, at: spaces)
            #expect(distance(unselected, pane) > 0.02, "\(text) has its own background in \(appearance)")
            #expect(distance(selected, unselected) > 0.06, "\(text) shows its selection in \(appearance)")
        }
    }

    /// The selection drawn by the chat follows an edit above it, and nothing else stays highlighted.
    @Test func theDrawnSelectionFollowsAToolLineOpenedAbove() throws {
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: root)
        var transcript = ChatTranscript(root: root)
        let call = ToolCall(id: "t", name: "Bash", input: .object(["command": .string("ls -la")]), status: .succeeded,
                            result: "total 0\nREADME.md", details: nil, children: [])
        view.apply(transcript.add(.tools([call])), from: transcript, renderer: renderer)
        view.apply(transcript.addUser("Bubble words to select here", queued: false), from: transcript, renderer: renderer)
        window.displayIfNeeded()
        view.setSelectedRange((view.conversation.string as NSString).range(of: "words to s"))
        #expect(highlighted(view) == [view.selectedRange()])
        view.apply(transcript.toggle(transcript.items[0].id), from: transcript, renderer: renderer)
        window.displayIfNeeded()
        #expect((view.conversation.string as NSString).substring(with: view.selectedRange()) == "words to s")
        #expect(highlighted(view) == [view.selectedRange()])
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(highlighted(view).isEmpty)
    }

    /// The same when earlier messages are put in above the selection.
    @Test func theDrawnSelectionFollowsHistoryPutInAbove() throws {
        let history: [HistoryEntry] = (1...20).flatMap { turn -> [HistoryEntry] in
            [.user("Question \(turn)"), .message(.assistant(AssistantBlock(messageID: "m\(turn)", block: .text("Answer \(turn)."), parentToolUseID: nil,
                                                                          isSynthetic: false, isAborted: false, error: nil, apiError: nil)))]
        }
        var transcript = ChatTranscript(root: root)
        let (view, window) = ChatRendererTests.chatView()
        defer { window.close() }
        let renderer = ChatRenderer(root: root)
        view.apply(transcript.load(history), from: transcript, renderer: renderer, until: .now)
        view.apply(transcript.addUser("Live bubble to select here", queued: false), from: transcript, renderer: renderer, until: .now)
        #expect(view.hasWaitingItems)
        view.setSelectedRange((view.conversation.string as NSString).range(of: "bubble to"))
        var frames = 0
        while view.hasWaitingItems, frames < 1_000 {
            view.apply([], from: transcript, renderer: renderer, until: .now)
            window.displayIfNeeded()
            frames += 1
        }
        #expect((view.conversation.string as NSString).substring(with: view.selectedRange()) == "bubble to")
        #expect(highlighted(view) == [view.selectedRange()])
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(highlighted(view).isEmpty)
    }

    /// Ranges TextKit draws a background for as a rendering attribute, joined where they touch.
    private func highlighted(_ view: ChatTextView) -> [NSRange] {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager else { return [] }
        var ranges: [NSRange] = []
        layout.enumerateRenderingAttributes(from: content.documentRange.location, reverse: false) { _, attributes, range in
            if attributes[.backgroundColor] != nil {
                let start = content.offset(from: content.documentRange.location, to: range.location)
                let next = NSRange(location: start, length: content.offset(from: range.location, to: range.endLocation))
                if let last = ranges.last, NSMaxRange(last) == next.location {
                    ranges[ranges.count - 1].length += next.length
                } else {
                    ranges.append(next)
                }
            }
            return true
        }
        return ranges
    }

    private func fragment(in view: ChatTextView, containing text: String) throws -> NSTextLayoutFragment {
        let layout = try #require(view.textLayoutManager)
        let content = try #require(layout.textContentManager)
        let offset = (view.string as NSString).range(of: text).location
        let location = try #require(content.location(content.documentRange.location, offsetBy: offset))
        return try #require(layout.textLayoutFragment(for: location))
    }

    /// The color drawn at the middle of the range, or `right` points right of its start.
    private func pixel(in view: ChatTextView, at range: NSRange, right: CGFloat? = nil) throws -> NSColor {
        let layout = try #require(view.textLayoutManager)
        let content = try #require(layout.textContentManager)
        let start = try #require(content.location(content.documentRange.location, offsetBy: range.location))
        let end = try #require(content.location(start, offsetBy: range.length))
        var segment = CGRect.null
        let textRange = try #require(NSTextRange(location: start, end: end))
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            segment = segment.union(frame)
            return true
        }
        let x = right.map { segment.minX + $0 } ?? segment.midX
        let point = CGPoint(x: x + view.textContainerOrigin.x, y: segment.midY + view.textContainerOrigin.y)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        return try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
    }

    private func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return 1 }
        return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
    }
}
