import AppKit
import Testing
@testable import VibeDiffCore
@testable import VibeDiff

/// The reader's place while the chat is hidden and text arrives.
@Suite(.serialized) @MainActor
struct ChatPlaceTests {
    /// paneWithoutAnimation: how the pane ends up after its animation; with the display asleep the animation never ends.
    enum Hiding: CaseIterable { case otherTab, commandJ, paneWithoutAnimation }

    @MainActor
    private final class Window {
        let fixture = WindowFixture()
        let controller: ProjectWindowController
        let keyboard: Keyboard
        private var count = 0

        init() {
            controller = fixture.open(command: nil)
            keyboard = Keyboard(controller)
        }

        var chat: ChatViewController { controller.rightPane.chats[0] }
        var view: ChatTextView { chat.textView }
        var clip: NSClipView { view.enclosingScrollView!.contentView }
        var distanceToEnd: CGFloat { view.frame.height - clip.documentVisibleRect.maxY }

        func add(_ items: Int, long: Bool) async {
            for _ in 0..<items {
                count += 1
                let text = "Item \(count). " + (long ? String(repeating: "A sentence that wraps in the pane. ", count: 12) : "Short.")
                chat.session.receive(.assistant(AssistantBlock(messageID: "m\(count)", block: .text(text), parentToolUseID: nil,
                                                               isSynthetic: false, isAborted: false, error: nil, apiError: nil)))
                chat.frameTick()
                await pump(0.01)
            }
        }

        func hide(_ way: Hiding) async {
            switch way {
            case .otherTab: controller.rightPane.newChat()
            case .commandJ: keyboard.press("j", code: 38, .command)
            case .paneWithoutAnimation: controller.split.sideItem.isCollapsed = true
            }
            if way == .commandJ {
                #expect(controller.split.sideItem.isCollapsed)
            } else {
                #expect(view.isHiddenOrHasHiddenAncestor)
            }
            await pump(0.3)
        }

        func show(_ way: Hiding) async {
            switch way {
            case .otherTab: controller.rightPane.show(controller.rightPane.chats[0])
            case .commandJ: keyboard.press("j", code: 38, .command)
            case .paneWithoutAnimation: controller.split.sideItem.isCollapsed = false
            }
            #expect(await waitUntil { !self.view.isHiddenOrHasHiddenAncestor })
            await pump(0.6)
        }

        /// As a person scrolls: a synthetic scroll event would stop the test run loop.
        func scrollByHand(toY y: CGFloat) {
            let scroll = view.enclosingScrollView!
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        }

        /// The text of the line at the top of the visible area.
        var topText: String {
            let point = CGPoint(x: 0, y: clip.documentVisibleRect.minY - view.textContainerOrigin.y)
            guard let layout = view.textLayoutManager, let fragment = layout.textLayoutFragment(for: point),
                  let paragraph = fragment.textElement as? NSTextParagraph else { return "" }
            return String(paragraph.attributedString.string.prefix(12))
        }
    }

    @Test(arguments: Hiding.allCases, [true, false])
    func aChatAtItsEndIsAtItsEndWhenShownAgain(_ way: Hiding, long: Bool) async {
        let window = Window()
        defer { window.fixture.tearDown() }
        await window.add(40, long: true)
        #expect(await waitUntil(3) { window.distanceToEnd <= 24 })

        await window.hide(way)
        await window.add(long ? 30 : 5, long: long)
        await window.show(way)
        #expect(window.distanceToEnd <= 24, "\(way) long \(long): \(window.distanceToEnd)")

        await window.add(5, long: true)
        await pump(0.2)
        #expect(window.distanceToEnd <= 24, "\(way) long \(long), following: \(window.distanceToEnd)")
    }

    /// The pane's animation is a live resize that lasts until the next toggle while the display is asleep.
    @Test func scrollingUpDuringAResizeKeepsThatPlace() async {
        let window = Window()
        defer { window.fixture.tearDown() }
        await window.add(40, long: true)
        await window.hide(.commandJ)
        #expect(window.view.followsEnd)
        window.scrollByHand(toY: window.clip.bounds.minY - 600)
        let place = window.topText
        await window.add(5, long: true)
        #expect(window.topText == place, "after a batch")
        await window.show(.commandJ)
        #expect(window.topText == place, "after the resize")
        #expect(window.distanceToEnd > 600)
    }

    @Test func scrollingBackToTheEndDuringAResizeFollowsAgain() async {
        let window = Window()
        defer { window.fixture.tearDown() }
        await window.add(40, long: true)
        window.scrollByHand(toY: window.clip.bounds.minY - 600)
        await window.hide(.commandJ)
        #expect(!window.view.followsEnd)
        window.scrollByHand(toY: window.view.frame.height - window.clip.bounds.height)
        await window.add(5, long: true)
        #expect(window.distanceToEnd <= 24, "after a batch: \(window.distanceToEnd)")
        await window.show(.commandJ)
        #expect(window.distanceToEnd <= 24, "after the resize: \(window.distanceToEnd)")
    }

    @Test func aPaneResizedWhileAnotherTabIsShownShowsTheEndOfTheChat() async {
        let window = Window()
        defer { window.fixture.tearDown() }
        await window.add(40, long: true)
        await window.hide(.otherTab)
        await window.add(5, long: true)
        let split = window.controller.split.splitView
        split.setPosition(split.bounds.width - 340, ofDividerAt: 1)
        split.layoutSubtreeIfNeeded()
        await window.show(.otherTab)
        #expect(window.view.frame.width < 400)
        #expect(window.distanceToEnd <= 24, "\(window.distanceToEnd)")
    }

    @Test(arguments: Hiding.allCases)
    func aReaderWhoScrolledUpKeepsTheirPlaceWhileHidden(_ way: Hiding) async {
        let window = Window()
        defer { window.fixture.tearDown() }
        await window.add(40, long: true)
        window.view.scroll(NSPoint(x: 0, y: window.view.frame.height / 2))
        await pump(0.2)
        let before = window.topText, place = window.clip.documentVisibleRect.minY
        #expect(before.hasPrefix("Item "))

        await window.hide(way)
        await window.add(30, long: true)
        await window.show(way)
        #expect(window.topText == before, "\(way): \(before) at \(place), then \(window.topText) at \(window.clip.documentVisibleRect.minY)")
        #expect(window.distanceToEnd > 1_000)
    }
}
