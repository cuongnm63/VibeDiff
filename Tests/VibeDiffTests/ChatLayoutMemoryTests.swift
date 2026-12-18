import AppKit
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// TextKit 2 keeps the layout of text it has shown while following the end; the chat drops what lies far from the visible text.
@Suite(.serialized) @MainActor
struct ChatLayoutMemoryTests {
    private let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)

    /// 150 code-heavy answers, about 290,000 characters, put in one by one at the end while the view follows them, as
    /// the chat streams. `between` runs after every 10 answers.
    private func followedChat(between: () async -> Void = {}) async -> (ChatTextView, NSWindow) {
        let (view, window) = ChatRendererTests.chatView()
        let renderer = ChatRenderer(root: root)
        var transcript = ChatTranscript(root: root)
        for turn in 1...150 {
            autoreleasepool {
                view.apply(transcript.add(.text(LongConversation.answer(turn), streaming: false)), from: transcript, renderer: renderer)
                view.scrollToEndOfDocument(nil)
                window.displayIfNeeded()
            }
            if turn % 10 == 0 { await between() }
        }
        return (view, window)
    }

    private func scroll(_ view: ChatTextView, to y: CGFloat) {
        let clip = view.enclosingScrollView!.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        view.enclosingScrollView!.reflectScrolledClipView(clip)
        view.window?.displayIfNeeded()
    }

    /// Characters of the text whose layout TextKit holds.
    private func laidOut(_ view: ChatTextView) -> Int {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager else { return 0 }
        var count = 0
        layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: []) { fragment in
            if fragment.state == .layoutAvailable {
                count += content.offset(from: fragment.rangeInElement.location, to: fragment.rangeInElement.endLocation)
            }
            return true
        }
        return count
    }

    /// The paragraph at the top of the visible area, and how far its top is above the visible area.
    private func top(_ view: ChatTextView) -> (offset: Int, above: CGFloat)? {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager,
              let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: view.visibleRect.minY - view.textContainerOrigin.y)) else { return nil }
        return (content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location),
                view.visibleRect.minY - view.textContainerOrigin.y - fragment.layoutFragmentFrame.minY)
    }

    @Test func followingALongChatKeepsLittleLayout() async {
        let (view, window) = await followedChat { await pump(0.05) }
        defer { window.close() }
        await pump(0.2)
        #expect(view.textStorage!.length > 4 * ChatTextView.laidOutLimit)
        // Under 20,000; 100,000 while each new item laid out the last one again and TextKit kept that layout.
        #expect(laidOut(view) < ChatTextView.laidOutLimit)
    }

    @Test func droppingLayoutKeepsTheReadersLine() async throws {
        let (view, window) = await followedChat()
        defer { window.close() }
        let layout = try #require(view.textLayoutManager)
        layout.ensureLayout(for: try #require(layout.textContentManager).documentRange)
        scroll(view, to: view.frame.height * 0.6)
        let before = try #require(top(view))
        #expect(laidOut(view) > ChatTextView.laidOutLimit)
        view.releaseDistantLayout()
        window.displayIfNeeded()
        let after = try #require(top(view))
        #expect(laidOut(view) < ChatTextView.laidOutLimit)
        #expect(after.offset == before.offset)
        #expect(abs(after.above - before.above) < 1, "moved by \(after.above - before.above) points")
    }

    @Test func aReaderAtTheEndStaysThere() async {
        let (view, window) = await followedChat()
        defer { window.close() }
        let gap = view.frame.height - view.visibleRect.maxY
        view.releaseDistantLayout()
        window.displayIfNeeded()
        #expect(abs(view.frame.height - view.visibleRect.maxY - gap) < 1)
        #expect(view.conversation.string.hasSuffix(String(LongConversation.answer(150).suffix(12))))
    }
}
