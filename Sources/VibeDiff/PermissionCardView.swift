import AppKit
import VibeDiffCore

/// A permission question: what the tool wants to do, and Allow, Allow Always and Deny.
final class PermissionCardView: ChatCardView {
    let allowButton = NSButton(title: "Allow", target: nil, action: nil)
    let allowAlwaysButton = NSButton(title: "Allow Always", target: nil, action: nil)
    let denyButton = NSButton(title: "Deny", target: nil, action: nil)
    let reasonField = NSTextField()
    /// What Allow Always does, one line per suggestion; empty when the button is hidden.
    let alwaysText: String

    override init(request: PermissionRequest, title: String, draft: CardDraft = CardDraft()) {
        // A suggestion to switch to a mode that skips questions (auto, bypassPermissions) is never sent back.
        let offersAlways = !request.suggestions.isEmpty && request.suggestions.allSatisfy { suggestion in
            guard let mode = suggestion["mode"] else { return suggestion["type"]?.stringValue != "setMode" }
            return mode.stringValue.map { PermissionMode.offered.contains(PermissionMode(rawValue: $0)) } ?? false
        }
        alwaysText = offersAlways ? request.suggestions.map(PermissionSuggestionText.describe).joined(separator: "\n") : ""
        super.init(request: request, title: title, draft: draft)
        build(offersAlways: offersAlways)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var answerControls: [NSControl] { [allowButton, allowAlwaysButton, denyButton] }

    private func build(offersAlways: Bool) {
        add(label(title, font: ChatTheme.title, color: ChatTheme.text))
        if let description = request.description, !description.isEmpty, !title.hasSuffix(description) {
            add(label(description, font: ChatTheme.small, color: ChatTheme.secondaryText))
        }
        if let path = request.blockedPath {
            add(label("Blocked path: \(path)", font: ChatTheme.small, color: ChatTheme.secondaryText))
        }
        let detail = Self.detail(request)
        if !detail.isEmpty {
            let field = label(detail, font: ChatTheme.code(11), color: ChatTheme.text)
            field.isSelectable = true
            add(field)
        }
        if offersAlways {
            add(label("Allow Always: " + alwaysText.replacingOccurrences(of: "\n", with: "; "),
                      font: ChatTheme.small, color: ChatTheme.secondaryText))
        }
        addField(reasonField, placeholder: "Reason for denying (optional)", text: draft.text) { [draft] in draft.text = $0 }

        for button in [allowButton, allowAlwaysButton, denyButton] {
            button.bezelStyle = .push
            button.controlSize = .regular
            button.target = self
        }
        allowButton.action = #selector(allow(_:))
        allowAlwaysButton.action = #selector(allowAlways(_:))
        denyButton.action = #selector(deny(_:))
        allowAlwaysButton.isHidden = !offersAlways
        stack.addArrangedSubview(row([allowButton, allowAlwaysButton, denyButton]))
    }

    /// The input as the card shows it: the command, the new content, or the changed text; at most 12 lines.
    static func detail(_ request: PermissionRequest) -> String {
        let input = request.input
        let text: String
        switch request.toolName {
        case "Write": text = input["content"]?.stringValue ?? ""
        case "Edit":
            let old = (input["old_string"]?.stringValue ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "- " + $0 }
            let new = (input["new_string"]?.stringValue ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "+ " + $0 }
            text = (old + new).joined(separator: "\n")
        default: text = ChatRenderer.inputText(name: request.toolName, input: input)
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.prefix(12).joined(separator: "\n")
        return lines.count > 12 ? shown + "\n\u{2026}" : shown.trimmingCharacters(in: .newlines)
    }

    @objc private func allow(_ sender: Any?) {
        answer(.allow(input: request.input), "Allowed \(title)")
    }

    @objc private func allowAlways(_ sender: Any?) {
        answer(.allow(input: request.input, permissions: request.suggestions), "Always allowed \(title)")
    }

    @objc private func deny(_ sender: Any?) {
        let reason = reasonField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        answer(.deny(message: reason.isEmpty ? "The user denied this request." : reason),
               reason.isEmpty ? "Denied \(title)" : "Denied \(title): \(reason)")
    }
}

/// What one of Claude Code's `permission_suggestions` does, in one line.
enum PermissionSuggestionText {
    static func describe(_ suggestion: JSONValue) -> String {
        let place = destination(suggestion["destination"]?.stringValue)
        switch suggestion["type"]?.stringValue {
        case "addRules", "replaceRules":
            let verb = switch suggestion["behavior"]?.stringValue {
            case "deny": "Always deny"
            case "ask": "Always ask before"
            default: "Always allow"
            }
            return "\(verb) \(rules(suggestion)) \(place)"
        case "removeRules":
            return "Remove the rules \(rules(suggestion)) \(place)"
        case "setMode":
            let mode = suggestion["mode"]?.stringValue ?? ""
            let what = switch mode {
            case "acceptEdits": "Accept edits"
            case "default": "Ask before each action"
            case "plan": "Plan only"
            default: "Switch to the \(mode) mode"
            }
            return "\(what) \(place)"
        case "addDirectories":
            return "Allow access to \(directories(suggestion)) \(place)"
        case "removeDirectories":
            return "Remove access to \(directories(suggestion)) \(place)"
        case let type:
            return "Change permissions (\(type ?? "unknown")) \(place)"
        }
    }

    private static func destination(_ value: String?) -> String {
        switch value {
        case "session", "cliArg": "for the rest of this session"
        case "localSettings": "in this project (writes .claude/settings.local.json)"
        case "projectSettings": "in this project (writes .claude/settings.json)"
        case "userSettings": "in all projects (writes ~/.claude/settings.json)"
        case let other: "(\(other ?? "unknown destination"))"
        }
    }

    private static func rules(_ suggestion: JSONValue) -> String {
        (suggestion["rules"]?.arrayValue ?? []).map { rule in
            let tool = rule["toolName"]?.stringValue ?? "?"
            let content = rule["ruleContent"]?.stringValue
            return "`" + (content.map { "\(tool)(\($0))" } ?? tool) + "`"
        }.joined(separator: ", ")
    }

    private static func directories(_ suggestion: JSONValue) -> String {
        (suggestion["directories"]?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: ", ")
    }
}
