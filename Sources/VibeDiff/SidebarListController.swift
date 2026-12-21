import AppKit
import VibeDiffCore

/// What `SidebarViewController` needs of a list.
protocol SidebarList {
    /// Called after every update of the model, also while the list is not shown.
    func update()
    func focus()
}

/// One list of the left pane: a title, an error, the tree, and a text when there is nothing to show.
class SidebarListController: NSViewController, SidebarList {
    let titleLabel = NSTextField(labelWithString: "")
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let emptyLabel = NSTextField(wrappingLabelWithString: "")
    let list: TreeListView
    /// In place of the title.
    var titleView: NSView { titleLabel }
    /// At the right of the title.
    var titleButton: NSView? { nil }
    /// Gives way to what a list puts below itself.
    private(set) var listBottom: NSLayoutConstraint!

    init(label: String) {
        list = TreeListView(label: label)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isSelectable = false

        let title = NSStackView(views: [titleView, NSView()] + [titleButton].compactMap(\.self))
        let top = NSStackView(views: [title, errorLabel])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 4
        top.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 4, right: 12)

        let root = NSView()
        for subview in [top, list, emptyLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        listBottom = list.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            title.widthAnchor.constraint(equalTo: top.widthAnchor, constant: -24),
            title.heightAnchor.constraint(equalToConstant: 28),
            errorLabel.widthAnchor.constraint(equalTo: top.widthAnchor, constant: -24),
            list.topAnchor.constraint(equalTo: top.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            listBottom,
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),
        ])
        view = root
        update()
    }

    /// Called after every update of the model, also while the list is not shown.
    func update() {}
    func focus() { list.focus() }
}
