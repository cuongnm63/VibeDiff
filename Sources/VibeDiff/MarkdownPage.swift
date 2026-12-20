import AppKit
import VibeDiffCore

/// A Markdown file as it reads, drawn as the answers in the chat are.
final class MarkdownPage: NSScrollView {
    private static let width: CGFloat = 820
    /// Longer ones are cut: the text is laid out in memory.
    private nonisolated static let limit = 400_000

    let textView = ChatTextView(usingTextLayoutManager: true)
    private var shown: (id: String, text: String)?
    private var task: Task<Void, Never>?
    private var renderedWidth: CGFloat = 0

    static func canShow(_ path: String) -> Bool { ["md", "markdown", "mdx"].contains((path as NSString).pathExtension.lowercased()) }

    init() {
        super.init(frame: .zero)
        textView.configure()
        textView.setAccessibilityLabel("Page")
        textView.backgroundColor = Theme.background
        textView.onLink = { if case .web(let url) = $0 { NSWorkspace.shared.open(url) } }
        documentView = textView
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = Theme.background
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Lines longer than this are hard to read.
    override func layout() {
        super.layout()
        let inset = NSSize(width: max(20, (contentView.bounds.width - Self.width) / 2), height: 20)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        // Tables are as wide as the page.
        let width = textView.textContainer?.size.width ?? 0
        if shown?.text.contains("|") == true, width != renderedWidth, !inLiveResize { render() }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }

    func show(_ text: String, of id: String) {
        guard shown?.id != id || shown?.text != text else { return }
        let isSame = shown?.id == id
        shown = (id, text)
        if !isSame { textView.showPage(NSAttributedString()) }
        render(isSame: isSame)
    }

    private func render(isSame: Bool = true) {
        guard let text = shown?.text else { return }
        task?.cancel()
        let width = textView.textContainer?.size.width ?? 0
        renderedWidth = width
        task = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { ChatMarkdownText(Self.render(text, width: width > 100 ? width : .greatestFiniteMagnitude)) }.value
            guard !Task.isCancelled, let self else { return }
            let place = contentView.bounds.origin
            textView.showPage(made.value)
            // What Claude writes meanwhile must not move the reader.
            contentView.scroll(to: isSame ? contentView.constrainBoundsRect(NSRect(origin: place, size: contentView.bounds.size)).origin : .zero)
            reflectScrolledClipView(contentView)
        }
    }

    func stop() { task?.cancel() }

    nonisolated static func render(_ source: String, width: CGFloat = .greatestFiniteMagnitude) -> NSAttributedString {
        var text = source.count > limit ? source.prefix(limit) + "\n\n\u{2026}" : source
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        // Settings at the top, between two lines of dashes, are no headings.
        if text.hasPrefix("---\n"), let end = text.range(of: "\n---\n") { text = "```\n" + text[text.index(text.startIndex, offsetBy: 4)..<end.lowerBound] + "\n```\n" + text[end.upperBound...] }
        return ChatMarkdown.render(ReviewText.clean(text), streaming: false, width: width)
    }
}
