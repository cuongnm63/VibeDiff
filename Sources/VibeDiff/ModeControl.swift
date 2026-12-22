import AppKit
import VibeDiffCore

/// How changes are shown: one column, two columns, or marks in the whole file.
final class ModeControl: NSStackView {
    private static let symbols: [DiffMode: String] = [.unified: "rectangle.split.1x2", .split: "rectangle.split.2x1", .full: "doc.plaintext"]
    let buttons = DiffMode.allCases.enumerated().map { index, mode in
        let button = IconButton(symbols[mode]!, mode.title, size: 24, pointSize: 13)
        button.tag = index
        Shortcuts.shared.tip(button, mode.title, #selector(ProjectWindowController.chooseMode(_:)), tag: index)
        return button
    }
    var onChoose: (DiffMode) -> Void = { _ in }
    var selected = DiffMode.unified { didSet { showSelected() } }

    /// Without a symbol for the whole file, which comes back with a second click on the others.
    private let returnsToFile: Bool

    init(returnsToFile: Bool = false) {
        self.returnsToFile = returnsToFile
        super.init(frame: .zero)
        spacing = 6
        for button in buttons {
            button.target = self
            button.action = #selector(clicked(_:))
            addArrangedSubview(button)
        }
        buttons.last?.isHidden = returnsToFile
        setAccessibilityLabel("Diff mode")
        showSelected()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func showSelected() {
        for (button, mode) in zip(buttons, DiffMode.allCases) {
            button.isOpen = mode == selected
            button.contentTintColor = mode == selected ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(mode == selected)
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        let mode = DiffMode.allCases[sender.tag]
        onChoose(returnsToFile && mode == selected ? .full : mode)
    }
}
