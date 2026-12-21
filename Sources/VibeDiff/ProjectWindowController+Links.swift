import AppKit
import VibeDiffCore

/// The places that were left by following a link, as in a browser.
struct CodeTrail {
    struct Stop: Equatable {
        let path: String
        /// From 1.
        let line: Int
        /// It was shown in full file mode only because a line of it was asked for.
        let showsWhole: Bool
    }

    private static let limit = 100
    private var back: [Stop] = []
    private var forward: [Stop] = []
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func leave(_ stop: Stop) {
        if back.last != stop { back.append(stop) }
        if back.count > Self.limit { back.removeFirst() }
        forward = []
    }

    mutating func goBack(from stop: Stop?) -> Stop? {
        guard let target = back.popLast() else { return nil }
        if let stop { forward.append(stop) }
        return target
    }

    mutating func goForward(from stop: Stop?) -> Stop? {
        guard let target = forward.popLast() else { return nil }
        if let stop { back.append(stop) }
        return target
    }
}

// MARK: From a name to its definition, and back

extension ProjectWindowController {
    func setUpLinks() {
        code.codeView.onOpenLink = { [weak self] in self?.open($0, area: $1) }
    }

    /// Reaches the window from whichever view has the keyboard.
    override func flagsChanged(with event: NSEvent) {
        code.codeView.commandChanged(event.modifierFlags)
        super.flagsChanged(with: event)
    }

    private func open(_ link: CodeLink, area: NSRect) {
        guard let file = model.selection, let tree = code.syntax.newTree else { return }
        linkTask?.cancel()
        if link.isDefinition { return showUsages(line: link.line, area: area) }
        linkTask = Task { [weak self, model] in
            let target = try? await model.read { try await $0.target(of: link, in: tree, path: file.path) }
            guard !Task.isCancelled, let self, model.selection?.id == file.id else { return }
            switch target {
            case .places([]): break
            case .places(let places) where places.count == 1: go(to: places[0].path, line: places[0].line, from: link.line)
            case .places(let places): showPlaces(places.map { ($0.path, $0.line ?? 1, $0.text, nil) }, title: "Definitions of \(link.name)", name: link.name, from: link.line, area: area)
            case .package(let name): showHint("\u{201C}\(link.name)\u{201D} comes from the package \(name), outside this project.", area: area)
            case .nothing, nil: showHint("No definition of \u{201C}\(link.name)\u{201D} found in this project.", area: area)
            }
        }
    }

    /// `left` is the line of the open file that Back returns to, from 0.
    func go(to path: String, line: Int?, from left: Int) {
        guard let file = model.selection else { return }
        if file.revision == nil { trail.leave(.init(path: file.path, line: left + 1, showsWhole: code.visitsLine)) }
        // Its tab must stay for the way back.
        model.keepSelection()
        openFile(path, line: line, showsWhole: path == file.path && file.revision == nil ? nil : true)
    }

    private var stop: CodeTrail.Stop? {
        guard let file = model.selection, file.revision == nil, let line = code.lineInView else { return nil }
        return .init(path: file.path, line: line + 1, showsWhole: code.visitsLine)
    }

    @objc func goBack(_ sender: Any?) { if let target = trail.goBack(from: stop) { go(to: target) } }
    @objc func goForward(_ sender: Any?) { if let target = trail.goForward(from: stop) { go(to: target) } }

    private func go(to stop: CodeTrail.Stop) {
        linkTask?.cancel()
        openFile(stop.path, line: stop.line, showsWhole: stop.showsWhole)
    }

    func showHint(_ text: String, area: NSRect, of view: NSView? = nil) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.preferredMaxLayoutWidth = 280
        let content = NSViewController()
        content.view = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: content.view.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: content.view.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: content.view.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: content.view.trailingAnchor, constant: -10),
        ])
        linkHint?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = content
        popover.show(relativeTo: area, of: view ?? code.codeView, preferredEdge: .maxY)
        linkHint = popover
    }
}

extension CodeViewController {
    func link(line: Int, utf16Offset: Int) -> CodeLink? {
        // The project around an old version is not the one it was used in.
        guard let file = model.selection, file.revision == nil, let link = syntax.newTree?.link(line: line, utf16Offset: utf16Offset) else { return nil }
        // A click on a definition shows who uses it.
        return !link.isDefinition || usageCounter.usages(atLine: line)?.0.name == link.name ? link : nil
    }

    /// The marked line while it is in view, or else the one at the top. From 0.
    var lineInView: Int? {
        let range = codeView.visibleRowRange
        let lines = range.compactMap { codeView.rows[$0].newLine }
        if let marked = codeView.markedLine, marked.side == .new, lines.contains(marked.line) { return marked.line }
        return lines.first
    }
}
