import AppKit

/// Colors and fonts of the chat pane, for light and dark.
enum ChatTheme {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static let background = Theme.background
    static let text = Theme.text
    static let secondaryText = dynamic(light: 0x6E7781, dark: 0x8C9099)
    static let bubble = dynamic(light: 0xEEF0F3, dark: 0x2C2E33)
    static let error = dynamic(light: 0xCF222E, dark: 0xE06C75)
    static let succeeded = dynamic(light: 0x1A7F37, dark: 0x6AAB73)
    static let cardBackground = dynamic(light: 0xF6F8FA, dark: 0x26282C)
    static let cardBorder = dynamic(light: 0xD0D7DE, dark: 0x3D4046)
    static let inputBackground = dynamic(light: 0xFFFFFF, dark: 0x2B2D31)
    static let inputBorder = dynamic(light: 0xD0D7DE, dark: 0x45484E)
    static let separator = Theme.separator

    static let bodySize: CGFloat = 13
    static let smallSize: CGFloat = 11.5

    static let body = NSFont.systemFont(ofSize: bodySize)
    static let small = NSFont.systemFont(ofSize: smallSize)
    static let smallBold = NSFont.systemFont(ofSize: smallSize, weight: .semibold)
    static let title = NSFont.systemFont(ofSize: bodySize, weight: .semibold)

    static func code(_ size: CGFloat = 12) -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Space between the pane's edge and the conversation.
    static let margin: CGFloat = 14
}
