import AppKit

/// A one-line field for a search text. It stays silent while an input method is composing, so half a Vietnamese word
/// starts no search, and Return and the arrows still belong to the input method.
final class QueryField: NSTextField, NSTextFieldDelegate {
    var onChange: (String) -> Void = { _ in }
    /// Gets editing commands such as `insertNewline:`; returns whether it handled the command.
    var onCommand: (Selector) -> Bool = { _ in false }

    init(placeholder: String) {
        super.init(frame: .zero)
        placeholderString = placeholder
        isBezeled = true
        bezelStyle = .roundedBezel
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        cell?.isScrollable = true
        font = .systemFont(ofSize: 13)
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func controlTextDidChange(_ notification: Notification) {
        guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        onChange(stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        !textView.hasMarkedText() && onCommand(command)
    }
}

/// The view that had the keyboard before a field took it.
struct FocusMemory {
    private weak var view: NSView?

    init(_ window: NSWindow?) {
        let responder = window?.firstResponder
        // While a field is edited the window's shared editor has the focus; the field is its delegate.
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            view = editor.delegate as? NSView
        } else {
            view = responder as? NSView
        }
    }

    /// Gives the keyboard back, or to `fallback` when that view is gone or hidden.
    func restore(or fallback: NSView) {
        let target = view.flatMap { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor ? $0 : nil } ?? fallback
        target.window?.makeFirstResponder(target)
    }
}
