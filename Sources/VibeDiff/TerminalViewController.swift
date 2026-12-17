import os
import AppKit
import SwiftTerm
import VibeDiffCore

private final class TerminalContainerView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

final class TerminalViewController: NSViewController, LocalProcessTerminalViewDelegate {
    private let folder: URL
    private var terminalView: LocalProcessTerminalView?
    private let host = NSView()
    private let bar = NSStackView()
    private let barLabel = NSTextField(labelWithString: "")
    private var started = false
    private var isShutDown = false
    private var session = 0

    init(folder: URL) {
        self.folder = folder
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var hasRunningCommand: Bool {
        guard let process = terminalView?.process, process.running else { return false }
        let shell = process.shellPid
        let fd = process.childfd
        guard shell > 0, fd >= 0 else { return false }
        let foreground = tcgetpgrp(fd)
        return foreground > 0 && foreground != shell
    }

    func focus() {
        guard let terminalView else { return }
        view.window?.makeFirstResponder(terminalView)
    }

    func shutdown() {
        isShutDown = true
        guard let terminalView else { return }
        let process = terminalView.process
        if let process, process.running {
            let shell = process.shellPid
            let fd = process.childfd
            if shell > 0, fd >= 0 {
                let foreground = tcgetpgrp(fd)
                if foreground > 0, foreground != shell { killpg(foreground, SIGHUP) }
                kill(shell, SIGHUP)
            }
        }
        terminalView.terminate()
        terminalView.processDelegate = nil
        terminalView.setProcessOutputHandler(nil)
        terminalView.removeFromSuperview()
        self.terminalView = nil
    }

    override func loadView() {
        let root = TerminalContainerView()
        root.onAppearanceChange = { [weak self] in self?.applyColors() }

        barLabel.lineBreakMode = .byTruncatingTail
        barLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        barLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: "Reopen Terminal", target: self, action: #selector(reopen(_:)))
        bar.orientation = .horizontal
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
        let options = TerminalOptions(scrollback: 5000)
        let terminal = LocalProcessTerminalView(frame: host.bounds, font: Self.font(), options: options)
        terminal.processDelegate = self
        terminal.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: host.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        terminalView = terminal
        applyColors()
    }

    private static func font() -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: 13)
            ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    private func applyColors() {
        guard let terminalView else { return }
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func color(_ v: CGFloat) -> NSColor { NSColor(srgbRed: v, green: v, blue: v, alpha: 1) }
        terminalView.nativeBackgroundColor = dark ? color(0.11) : color(0.98)
        terminalView.nativeForegroundColor = dark ? color(0.85) : color(0.12)
        terminalView.caretColor = dark ? color(0.85) : color(0.12)
        terminalView.selectedTextBackgroundColor = dark
            ? NSColor(srgbRed: 0.24, green: 0.34, blue: 0.52, alpha: 1)
            : NSColor(srgbRed: 0.70, green: 0.82, blue: 0.98, alpha: 1)
    }

    private func startIfPossible() {
        guard !started, !isShutDown, view.window != nil,
              !view.isHiddenOrHasHiddenAncestor, view.bounds.width >= 100,
              let terminalView else { return }
        started = true
        start(terminalView)
    }

    private func start(_ terminal: LocalProcessTerminalView) {
        session += 1
        let current = session
        let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
        let environment = ShellEnvironment.make(from: ProcessInfo.processInfo.environment)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.isShutDown, self.session == current else { return }
            self.terminalView?.send(txt: "claude\n")
        }
    }

    @objc private func reopen(_ sender: Any?) {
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
        showBar("The shell could not start: \(error).")
    }
}
