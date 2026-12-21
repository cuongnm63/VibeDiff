import os
import AppKit
import SwiftTerm
import VibeDiffCore

class TerminalContainerView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

/// Passes everything on to the terminal view, which is its own delegate, except a program's question for the clipboard (OSC 52).
/// The view answers that one with what the user copied last, and its method cannot be overridden.
final class ClipboardGuard: TerminalViewDelegate {
    private func view(_ source: TerminalView) -> LocalProcessTerminalView? { source as? LocalProcessTerminalView }

    func clipboardRead(source: TerminalView) -> Data? { nil }
    func clipboardCopy(source: TerminalView, content: Data) { view(source)?.clipboardCopy(source: source, content: content) }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view(source)?.send(source: source, data: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { view(source)?.sizeChanged(source: source, newCols: newCols, newRows: newRows) }
    func setTerminalTitle(source: TerminalView, title: String) { view(source)?.setTerminalTitle(source: source, title: title) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { view(source)?.hostCurrentDirectoryUpdate(source: source, directory: directory) }
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) { view(source)?.requestOpenLink(source: source, request: request) }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class TerminalViewController: NSViewController, LocalProcessTerminalViewDelegate {
    // The host shows the terminal's background around it, so the text does not touch the pane's edge.
    static let leftInset: CGFloat = 8
    static let topInset: CGFloat = 6

    private let folder: URL
    private let startupCommand: String?
    /// Asked each time a shell starts.
    private let account: () -> ClaudeAccount?
    private(set) var terminalView: LocalProcessTerminalView?
    // The view holds its delegate weakly.
    private let clipboardGuard = ClipboardGuard()
    private let host = NSView()
    private let bar = NSStackView()
    private let barLabel = NSTextField(labelWithString: "")
    private var mayStart = false
    private var started = false
    private var isShutDown = false
    private var session = 0
    private(set) var startupCommandScheduled = false
    var isReopenBarVisible: Bool { !bar.isHidden }

    init(folder: URL, startupCommand: String? = nil, account: @escaping () -> ClaudeAccount? = { nil }) {
        self.folder = folder
        self.account = account
        self.startupCommand = startupCommand
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The shell and the foreground process group of its terminal.
    func foreground() -> (shell: pid_t, group: pid_t)? {
        guard let process = terminalView?.process, process.running, process.shellPid > 1,
              case .success(.some(let descriptor)) = process.duplicatePrimaryDescriptor() else { return nil }
        defer { close(descriptor) }
        let group = tcgetpgrp(descriptor)
        return group > 0 ? (process.shellPid, group) : nil
    }

    var hasRunningCommand: Bool {
        foreground().map { $0.group != $0.shell } ?? false
    }

    var hasFocus: Bool {
        guard let terminalView, !terminalView.isHiddenOrHasHiddenAncestor, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder === terminalView || responder.isDescendant(of: terminalView)
    }

    func focus() {
        guard let terminalView, !terminalView.isHiddenOrHasHiddenAncestor else { return }
        view.window?.makeFirstResponder(terminalView)
    }

    /// Releases the terminal; the caller hangs up the shell and its job with the teardown, and escalates for what survives.
    @discardableResult
    func shutdown() -> ProcessTeardown? {
        isShutDown = true
        guard let terminalView else { return nil }
        let teardown = foreground().map {
            ProcessTeardown(shell: $0.shell, group: $0.group == $0.shell ? nil : $0.group, signal: SIGHUP, patience: 0)
        }
        terminalView.terminate()
        terminalView.processDelegate = nil
        terminalView.setProcessOutputHandler(nil)
        terminalView.removeFromSuperview()
        self.terminalView = nil
        return teardown
    }

    override func loadView() {
        let root = TerminalContainerView()
        host.wantsLayer = true
        root.onAppearanceChange = { [weak self] in self?.applyColors() }

        barLabel.lineBreakMode = .byTruncatingTail
        barLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        barLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: "Reopen Terminal", target: self, action: #selector(reopen(_:)))
        bar.orientation = .horizontal
        bar.distribution = .fill
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        bar.addArrangedSubview(barLabel)
        bar.addArrangedSubview(button)
        bar.isHidden = true

        let stack = NSStackView(views: [host, bar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.setContentHuggingPriority(.defaultLow, for: .vertical)
        host.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .vertical)
        host.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = root
        installTerminalView()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        startIfPossible()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        startIfPossible()
    }

    private func installTerminalView() {
        let terminal = Self.makeTerminal(in: host, delegate: clipboardGuard, folder: folder)
        terminal.processDelegate = self
        terminalView = terminal
        applyColors()
    }

    static func makeTerminal(in host: NSView, delegate: ClipboardGuard, folder: URL) -> LocalProcessTerminalView {
        let options = TerminalOptions(scrollback: 5000)
        let terminal = ProjectTerminalView(frame: host.bounds, font: font(), options: options)
        terminal.folder = folder
        terminal.linkHighlightMode = .hover
        terminal.terminalDelegate = delegate
        terminal.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: leftInset),
            terminal.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: host.topAnchor, constant: topInset),
            terminal.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        return terminal
    }

    static func font() -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: 14)
            ?? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    }

    private func applyColors() {
        guard let terminalView else { return }
        Self.applyColors(to: terminalView, host: host, appearance: view.effectiveAppearance)
    }

    /// `appearance`: the outer view's, which reports the change; the host inside still has the old one then.
    static func applyColors(to terminalView: LocalProcessTerminalView, host: NSView, appearance: NSAppearance) {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func color(_ v: CGFloat) -> NSColor { NSColor(srgbRed: v, green: v, blue: v, alpha: 1) }
        terminalView.nativeBackgroundColor = dark ? NSColor(srgbRed: 0x19 / 255, green: 0x1A / 255, blue: 0x1C / 255, alpha: 1) : color(1)
        host.layer?.backgroundColor = terminalView.nativeBackgroundColor.cgColor
        terminalView.nativeForegroundColor = dark ? color(0.85) : color(0.12)
        terminalView.caretColor = dark ? color(0.85) : color(0.12)
        terminalView.selectedTextBackgroundColor = dark
            ? NSColor(srgbRed: 0.24, green: 0.34, blue: 0.52, alpha: 1)
            : NSColor(srgbRed: 0.70, green: 0.82, blue: 0.98, alpha: 1)
    }

    /// Call when the terminal is first shown, also behind a collapsed pane; the shell waits for the pane's final size.
    func startShell() {
        mayStart = true
        startIfPossible()
    }

    private func startIfPossible() {
        guard mayStart, !started, !isShutDown, view.window != nil, view.bounds.width >= 100,
              let terminalView else { return }
        started = true
        start(terminalView)
    }

    private func start(_ terminal: LocalProcessTerminalView) {
        session += 1
        let current = session
        let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
        let base = ShellEnvironment.make(from: ProcessInfo.processInfo.environment)
        let environment = (account()?.environment(from: base) ?? base)
            .map { "\($0.key)=\($0.value)" }

        terminal.setProcessOutputHandler(Self.firstOutputHandler { [weak self] in
            self?.sendClaude(session: current)
        })
        terminal.startProcess(
            executable: shell, args: [], environment: environment,
            execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: folder.path)
    }

    // Runs off the main thread once, after the shell's first output.
    private nonisolated static func firstOutputHandler(
        _ onFirst: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let fired = OSAllocatedUnfairLock(initialState: false)
        return {
            let first = fired.withLock { state -> Bool in
                defer { state = true }
                return !state
            }
            if first { DispatchQueue.main.async { MainActor.assumeIsolated { onFirst() } } }
        }
    }

    private func sendClaude(session current: Int) {
        terminalView?.setProcessOutputHandler(nil)
        guard let startupCommand else { return }
        startupCommandScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.isShutDown, self.session == current else { return }
            self.terminalView?.send(txt: startupCommand + "\n")
        }
    }

    @objc private func reopen(_ sender: Any?) { reopenTerminal() }

    func reopenTerminal() {
        terminalView?.removeFromSuperview()
        terminalView = nil
        bar.isHidden = true
        installTerminalView()
        if let terminalView { start(terminalView) }
        focus()
    }

    private func showBar(_ message: String) {
        barLabel.stringValue = message
        bar.isHidden = false
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !isShutDown, source === terminalView else { return }
        session += 1
        showBar(exitCode.map { "The shell exited with code \($0)." } ?? "The shell was stopped by a signal.")
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard !isShutDown, source === terminalView else { return }
        session += 1
        showBar("The shell could not start: \(Self.reason(error))")
    }

    static func reason(_ error: LocalProcessError) -> String {
        func system(_ code: Int32) -> String { String(cString: strerror(code)) }
        switch error {
        case .alreadyRunning: return "A shell is already running in this terminal."
        case .notRunning: return "No shell is running in this terminal."
        case .forkFailed(let code): return "The system could not create a process (\(system(code)))."
        case .writeChannelFailed(let code): return "The terminal could not open its input channel (\(system(code)))."
        case .writeFailed(let code, _): return "The terminal could not send input to the shell (\(system(code)))."
        case .descriptorDuplicationFailed(let code): return "The terminal could not duplicate its connection to the shell (\(system(code)))."
        }
    }
}
