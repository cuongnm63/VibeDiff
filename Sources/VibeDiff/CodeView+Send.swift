import AppKit
import VibeDiffCore

/// What is selected, for a message to Claude.
struct SelectedCode: Equatable {
    /// From 1.
    let lines: ClosedRange<Int>
    let isOld: Bool
    let text: String
}

/// Floats at the end of a selection.
final class SelectionButton: NSButton {
    static let height: CGFloat = 26

    init() {
        super.init(frame: .zero)
        title = "Send to Claude"
        font = .systemFont(ofSize: 13, weight: .semibold)
        image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        symbolConfiguration = .init(pointSize: 12, weight: .medium)
        imagePosition = .imageLeading
        imageHugsTitle = true
        isBordered = false
        contentTintColor = .white
        refusesFirstResponder = true
        Shortcuts.shared.tip(self, "Put the selected code in the chat", #selector(ProjectWindowController.sendSelectionToClaude(_:)))
        wantsLayer = true
        shadow = NSShadow()
        isHidden = true
        let size = intrinsicContentSize
        setFrameSize(NSSize(width: ceil(size.width) + 16, height: Self.height))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        Theme.claudeButton.setFill()
        shape.fill()
        if isHighlighted {
            NSColor.white.withAlphaComponent(0.14).setFill()
            shape.fill()
        }
        super.draw(dirtyRect)
    }
}

extension CodeView {
    /// The selection and its lines. Old and new lines together read as a diff; a fold inside shows that lines are left out.
    var selectedCode: SelectedCode? {
        guard let (start, end) = wholeSelection, let diff, !rows.isEmpty else { return nil }
        let rows = layout.all
        var old: [Int] = [], new: [Int] = [], marked: [String] = [], hasFold = false
        for index in start.row...min(end.row, rows.count - 1) {
            // Dragged to the start of a line takes nothing of it.
            if index == end.row, index > start.row, end.utf16Offset == 0 { continue }
            let row = rows[index]
            if case .fold = row { hasFold = true; marked.append("  \u{2026}") }
            guard let (side, line) = row.line(in: selectionColumn.side) else { continue }
            if side == .old { old.append(line) } else { new.append(line) }
            let mark = !row.isChange ? " " : side == .old ? "-" : "+"
            marked.append("\(mark) \(diff.line(of: row, in: selectionColumn.side) ?? "")")
        }
        let isMixed = !old.isEmpty && !new.isEmpty
        let text = isMixed || hasFold ? marked.joined(separator: "\n") : selectedString
        let lines = new.isEmpty ? old : new
        guard let first = lines.min(), let last = lines.max(), text.contains(where: { !$0.isWhitespace }) else { return nil }
        return SelectedCode(lines: (first + 1)...(last + 1), isOld: new.isEmpty, text: text)
    }

    /// Below the end of the selection that the pointer or the keys reached last, or above it where there is no room.
    func placeSendButton() {
        guard onSendSelection != nil, let head, selectedCode != nil, let (start, _) = ordered else { return hideSendButton() }
        let visible = visibleRect, column = selectionColumn, size = sendButton.frame.size
        let top = top(ofRow: head.row)
        var x = column.textMinX
        if let line = displayLine(head.row, in: column.side) {
            x = area(of: head.utf16Offset..<head.utf16Offset, in: line, top: top, column: column).minX
        }
        var y = head == start ? top - size.height - 4 : top + lineHeight + 4
        if y < visible.minY { y = top + lineHeight + 4 }
        if y + size.height > visible.maxY { y = top - size.height - 4 }
        sendButton.setFrameOrigin(NSPoint(x: max(column.textMinX + 4, min(x, visible.maxX - size.width - 12)),
                                          y: max(visible.minY + 4, min(y, visible.maxY - size.height - 4))))
        if sendButton.superview == nil {
            sendButton.target = self
            sendButton.action = #selector(sendSelection(_:))
            addSubview(sendButton)
        }
        sendButton.isHidden = false
    }

    func hideSendButton() { if !sendButton.isHidden { sendButton.isHidden = true } }

    @objc func sendSelection(_ sender: Any?) {
        hideSendButton()
        onSendSelection?()
    }
}
