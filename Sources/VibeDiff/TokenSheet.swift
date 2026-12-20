import AppKit
import VibeDiffCore

extension ProjectWindowController {
    private static let tokenPage = URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")!

    /// Bitbucket has no program that knows the user's login, so they make a token for the app. It goes into the keychain.
    func askForToken() {
        guard let window, window.attachedSheet == nil, let store = reviewMonitors.bitbucketToken else { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = "Log in to Bitbucket"
        alert.informativeText = """
        Make an API token with scopes for Bitbucket and paste it here. It needs:

        read:user:bitbucket
        read:repository:bitbucket
        read:pullrequest:bitbucket
        write:pullrequest:bitbucket

        VibeDiff keeps it in your keychain and sends it only to Bitbucket.
        """
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 300, height: 24))
        field.placeholderString = "API token"
        field.setAccessibilityLabel("API token")
        let link = NSButton(title: "Create a Token on atlassian.com\u{2026}", target: nil, action: nil)
        link.isBordered = false
        link.contentTintColor = .linkColor
        link.sizeToFit()
        let opener = MenuAction("") { NSWorkspace.shared.open(Self.tokenPage) }
        link.target = opener
        link.action = #selector(MenuAction.choose(_:))
        link.setFrameOrigin(.zero)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        content.addSubview(field)
        content.addSubview(link)
        alert.accessoryView = content
        alert.addButton(withTitle: "Log In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            // The button holds it only weakly.
            _ = opener
            let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            field.stringValue = ""
            guard response == .alertFirstButtonReturn, !token.isEmpty else { return }
            self?.save(token, in: store)
        }
    }

    private func save(_ token: String, in store: KeychainToken) {
        Task { [weak self, reviewMonitors] in
            do {
                try await reviewMonitors.check(token)
                try await store.write(token)
                reviewMonitors.refresh(.bitbucket)
            } catch {
                let reason = (error as? ReviewProblem).map { $0.needsLogin ? "Bitbucket does not accept this token. It may be incomplete or expired." : $0.text }
                self?.report("Could not log in to Bitbucket", reason ?? error.localizedDescription)
            }
        }
    }
}
