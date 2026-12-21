import AppKit
import VibeDiffCore

/// People and teams to ask for a review, each with a box, and a field that finds them.
final class ReviewerPicker: NSViewController {
    let field = QueryField(placeholder: "Find a person")
    let list = TreeListView(label: "People")
    let sendButton = NSButton(title: "", target: nil, action: nil)
    private let messageLabel = NSTextField(wrappingLabelWithString: "Loading\u{2026}")
    private let load: () async throws -> [ReviewerCandidate]
    private let send: ([ReviewerCandidate]) async throws -> Void
    private var people: [ReviewerCandidate] = []
    private(set) var chosen: [ReviewerCandidate] = []
    private var isSending = false
    private var task: Task<Void, Never>?
    var onDone: () -> Void = {}
    var message: String { messageLabel.isHidden ? "" : messageLabel.stringValue }

    init(load: @escaping () async throws -> [ReviewerCandidate], send: @escaping ([ReviewerCandidate]) async throws -> Void) {
        (self.load, self.send) = (load, send)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        field.onChange = { [weak self] _ in self?.show() }
        field.onCommand = { [weak self] command in
            guard let self else { return false }
            switch command {
            case #selector(NSResponder.insertNewline(_:)): returnPressed()
            case #selector(NSResponder.moveDown(_:)): list.focus()
            case #selector(NSResponder.cancelOperation(_:)): onDone()
            default: return false
            }
            return true
        }
        list.onCheck = { [weak self] in self?.toggle($0) }
        list.onOpen = { [weak self] in self?.toggle($0.id) }
        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.textColor = .secondaryLabelColor
        sendButton.target = self
        sendButton.action = #selector(sendPressed(_:))
        let root = NSView()
        for child in [field, list, messageLabel, sendButton] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 320),
            root.heightAnchor.constraint(equalToConstant: 340),
            field.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            list.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: messageLabel.topAnchor, constant: -6),
            messageLabel.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            messageLabel.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            messageLabel.bottomAnchor.constraint(equalTo: sendButton.topAnchor, constant: -6),
            sendButton.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            sendButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        view = root
        show()
        task = Task { [weak self, load] in
            do {
                let found = try await load()
                guard !Task.isCancelled else { return }
                self?.people = found
                if found.contains(where: \.isTeam) { self?.field.placeholderString = "Find a person or a team" }
                self?.say(found.isEmpty ? "Nobody else can be asked here." : "")
                self?.show()
            } catch {
                if !Task.isCancelled { self?.say((error as? ReviewProblem)?.text ?? error.localizedDescription) }
            }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
    }

    private func say(_ text: String) {
        messageLabel.stringValue = text
        messageLabel.isHidden = text.isEmpty
    }

    private func show() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        let shown = people.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.detail.localizedStandardContains(query) }
        list.show(shown.map {
            TreeRow(id: Self.id($0), name: $0.name, symbol: $0.isTeam ? "person.2" : nil, trailing: $0.detail, check: chosen.contains($0) ? .on : .off, checkLabel: "Ask")
        })
        let asked = chosen.contains(where: \.isTeam) ? "Reviewers" : "People"
        sendButton.title = chosen.count > 1 ? "Ask \(chosen.count) \(asked) for a Review" : "Ask for a Review"
        sendButton.toolTip = chosen.map(\.name).joined(separator: ", ")
        sendButton.isEnabled = !chosen.isEmpty && !isSending
    }

    /// A team can have the name of a person.
    private static func id(_ candidate: ReviewerCandidate) -> String { candidate.isTeam ? "team:" + candidate.name : candidate.name }

    private func toggle(_ id: String) {
        guard let person = people.first(where: { Self.id($0) == id }), !isSending else { return }
        if let index = chosen.firstIndex(of: person) { chosen.remove(at: index) } else { chosen.append(person) }
        show()
    }

    /// Takes the only one that was found; with nothing typed it sends.
    private func returnPressed() {
        if field.stringValue.isEmpty { return sendPressed(nil) }
        guard let first = list.rows.first else { return NSSound.beep() }
        if !chosen.contains(where: { Self.id($0) == first.id }) { toggle(first.id) }
        field.stringValue = ""
        show()
    }

    @objc private func sendPressed(_ sender: Any?) {
        guard !chosen.isEmpty, !isSending else { return NSSound.beep() }
        isSending = true
        say("Asking\u{2026}")
        show()
        task = Task { [weak self, send, chosen] in
            do {
                try await send(chosen)
                self?.onDone()
            } catch {
                self?.isSending = false
                self?.say((error as? ReviewProblem)?.text ?? error.localizedDescription)
                self?.show()
            }
        }
    }
}
