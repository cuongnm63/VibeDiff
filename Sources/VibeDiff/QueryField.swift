import AppKit

/// A one-line field for a search text. It stays silent while an input method is composing, so half a Vietnamese word
/// starts no search, and Return and the arrows still belong to the input method.
final class QueryField: NSTextField, NSTextFieldDelegate {
    var onChange: (String) -> Void = { _ in }
    /// Gets editing commands such as `insertNewline:`; returns whether it handled the command.
    var onCommand: (Selector) -> Bool = { _ in false }
    var isComposing: Bool { (currentEditor() as? NSTextView)?.hasMarkedText() ?? false }
    private var wasComposing = false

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
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(selectionChanged), name: NSTextView.didChangeSelectionNotification, object: nil)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            center.addObserver(self, selector: #selector(undoneOrRedone), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func controlTextDidChange(_ notification: Notification) {
        if isComposing { return }
        wasComposing = false
        onChange(stringValue)
    }

    /// AppKit reports the end of composing as a change, except when the text is given up: then only the selection moves,
    /// and that is told before the composing is over.
    @objc private func selectionChanged(_ notification: Notification) {
        guard let editor = currentEditor(), notification.object as? NSText === editor, isComposing else { return }
        wasComposing = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.wasComposing, !self.isComposing else { return }
                self.wasComposing = false
                self.onChange(self.stringValue)
            }
        }
    }

    // Undo and redo change the text without a change notification.
    @objc private func undoneOrRedone(_ notification: Notification) {
        guard let editor = currentEditor(), notification.object as? UndoManager === editor.undoManager, !isComposing else { return }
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
