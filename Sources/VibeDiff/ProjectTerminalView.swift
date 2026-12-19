import AppKit
import SwiftTerm
import VibeDiffCore

/// Opens a link on a click: files of the project in the app, the rest as the terminal library does.
final class ProjectTerminalView: LocalProcessTerminalView {
    /// Where its process was started.
    var folder: URL?
    private var hasCommand = false

    private var project: ProjectWindowController? { window?.windowController as? ProjectWindowController }

    override func mouseUp(with event: NSEvent) {
        hasCommand = event.modifierFlags.contains(.command)
        defer { hasCommand = false }
        // A click belongs to a program that asked for the mouse, and the second one of a double click selects a word.
        let opens = hasCommand || currentMouseMode == .off && event.clickCount == 1
            && event.modifierFlags.isDisjoint(with: [.shift, .option, .control])
        if opens { return super.mouseUp(with: event) }
        linkHighlightMode = .hoverWithModifier
        super.mouseUp(with: event)
        linkHighlightMode = .hover
    }

    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if let file = file(request.link) {
            project?.openFile(file.path, line: file.line)
        } else if hasCommand || Self.isAddress(request.link) {
            super.requestOpenLink(source: source, request: request)
        }
    }

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        let command = NSEvent.modifierFlags.contains(.command)
        guard command || currentMouseMode == .off else { return false }
        if file(link) != nil { return true }
        return (command || Self.isAddress(link)) && super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
    }

    /// Anything else is a path, which a plain click opens only in the app.
    private static func isAddress(_ link: String) -> Bool {
        !link.hasPrefix("file:") && link.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.\-]*:/) != nil
    }

    private func file(_ link: String) -> FileReference? {
        guard let root = project?.model.root else { return nil }
        let current = process.running ? LiveProcesses.folder(of: process.shellPid) : nil
        return FileReference(link, root: root, folders: [current, folder, root].compactMap(\.self))
    }
}
