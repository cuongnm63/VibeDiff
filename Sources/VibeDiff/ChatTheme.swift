import AppKit

/// Colors and fonts of the chat pane, for light and dark.
enum ChatTheme {
    nonisolated private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    /// Translucent, so a selection drawn under it still shows.
    nonisolated private static func overlay(light: UInt32, _ lightAlpha: CGFloat, dark: UInt32, _ darkAlpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? rgb(dark).withAlphaComponent(darkAlpha) : rgb(light).withAlphaComponent(lightAlpha)
        }
    }

    nonisolated private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static let background = Theme.background
    nonisolated static let text = Theme.text
    nonisolated static let secondaryText = dynamic(light: 0x656D76, dark: 0x9196A0)
    // Over the pane's background these read as 0xEEF0F3 and 0x2C2E33.
    nonisolated static let bubble = overlay(light: 0x556987, 0.1, dark: 0xAAB5CC, 0.1)
    static let error = dynamic(light: 0xCF222E, dark: 0xE06C75)
    static let succeeded = dynamic(light: 0x1A7F37, dark: 0x6AAB73)
    static let cardBackground = dynamic(light: 0xF6F8FA, dark: 0x26282C)
    static let cardBorder = dynamic(light: 0xD0D7DE, dark: 0x3D4046)
    static let inputBackground = dynamic(light: 0xFFFFFF, dark: 0x2B2D31)
    static let inputBorder = dynamic(light: 0xD0D7DE, dark: 0x45484E)
    static let separator = Theme.separator
    // Over the pane's background these read as 0xF3F4F6 and 0x2A2B2F.
    nonisolated static let codeBackground = overlay(light: 0x374869, 0.06, dark: 0xB4B5C5, 0.08)
    nonisolated static let link = dynamic(light: 0x0969DA, dark: 0x589DF6)
    nonisolated static let quoteBar = dynamic(light: 0xD0D7DE, dark: 0x4A4D54)

    nonisolated static let bodySize: CGFloat = 13
    nonisolated static let smallSize: CGFloat = 11.5

    // Computed, as NSFont is not Sendable: the markdown renderer also runs off the main thread.
    nonisolated static var body: NSFont { NSFont.systemFont(ofSize: bodySize) }
    nonisolated static var small: NSFont { NSFont.systemFont(ofSize: smallSize) }
    static let smallBold = NSFont.systemFont(ofSize: smallSize, weight: .semibold)
    static let title = NSFont.systemFont(ofSize: bodySize, weight: .semibold)

    nonisolated static func heading(_ level: Int) -> NSFont {
        NSFont.systemFont(ofSize: level == 1 ? 17 : level == 2 ? 15 : bodySize, weight: .semibold)
    }

    nonisolated static func code(_ size: CGFloat = 12) -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Space between the pane's edge and the conversation.
    static let margin: CGFloat = 14
}
