import AppKit

/// A plain text field of several lines that says what belongs in it while it is empty.
class PlaceholderTextView: NSTextView {
    var placeholder = ""

    /// As typed: no typographic quotes or dashes.
    func setUpPlainText(font: NSFont, color: NSColor) {
        self.font = font
        textColor = color
        isRichText = false
        allowsUndo = true
        drawsBackground = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let origin = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        NSAttributedString(string: placeholder, attributes: [
            .font: font ?? .systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.placeholderTextColor,
        ]).draw(at: origin)
    }
}
