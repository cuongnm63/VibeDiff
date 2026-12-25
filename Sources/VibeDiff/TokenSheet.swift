import AppKit
import VibeDiffCore

extension ProjectWindowController {
    private static let tokenPage = URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")!

    /// Bitbucket has no program that knows the user's login, so they make a token for the app. It goes into the keychain.
    func askForToken() {
        guard let store = reviewMonitors.bitbucketToken else { return NSSound.beep() }
        askForSecret("Log in to Bitbucket", """
        Make an API token with scopes for Bitbucket and paste it here. It needs:

        read:user:bitbucket
        read:repository:bitbucket
        read:pullrequest:bitbucket
        write:pullrequest:bitbucket

        VibeDiff keeps it in your keychain and sends it only to Bitbucket.
        """, name: "API token", link: "Create a Token on atlassian.com\u{2026}", page: Self.tokenPage, button: "Log In") { $0.save($1, in: store) }
    }

    /// `page`: where the user makes it.
    func askForSecret(_ title: String, _ text: String, name: String, link linkTitle: String, page: URL, button: String, then work: @escaping (ProjectWindowController, String) -> Void) {
        guard let window, window.attachedSheet == nil else { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 300, height: 24))
        field.placeholderString = name
        field.setAccessibilityLabel(name)
        let link = NSButton(title: linkTitle, target: nil, action: nil)
        link.isBordered = false
        link.contentTintColor = .linkColor
        link.sizeToFit()
        let opener = MenuAction("") { NSWorkspace.shared.open(page) }
        link.target = opener
        link.action = #selector(MenuAction.choose(_:))
        link.setFrameOrigin(.zero)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        content.addSubview(field)
        content.addSubview(link)
        alert.accessoryView = content
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            // The button holds it only weakly.
            _ = opener
            let secret = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            field.stringValue = ""
            guard response == .alertFirstButtonReturn, !secret.isEmpty, let self else { return }
            work(self, secret)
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
