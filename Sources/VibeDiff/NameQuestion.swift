import AppKit

extension NSWindow {
    /// `text` explains what a name leads to while it is typed.
    func askForName(_ title: String, button: String, name: String, accepts: @escaping (String) -> Bool, text: @escaping (String) -> String, then work: @escaping (String) -> Void) {
        guard attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        let field = NameField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name, such as Work"
        field.stringValue = name
        let confirm = alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        field.onChange = { [weak alert, weak confirm] name in
            alert?.informativeText = text(name)
            confirm?.isEnabled = accepts(name)
        }
        field.onChange(field.name)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: self) { response in
            if response == .alertFirstButtonReturn, accepts(field.name) { work(field.name) }
        }
    }
}

private final class NameField: NSTextField {
    var onChange: (String) -> Void = { _ in }
    var name: String { stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onChange(name)
    }
}
