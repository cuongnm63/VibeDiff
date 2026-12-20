import AppKit

/// Colors and fonts of the chat pane, for light and dark.
enum ChatTheme {
    nonisolated private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    nonisolated private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static let background = Theme.background
    /// Brighter than code: prose is read in longer stretches.
    nonisolated static let text = dynamic(light: 0x1F2328, dark: 0xD6D8DD)
    nonisolated static let strongText = dynamic(light: 0x000000, dark: 0xFFFFFF)
    nonisolated static let secondaryText = dynamic(light: 0x656D76, dark: 0x9196A0)
    // Opaque: a translucent fill makes the layer commit rasterize on the CPU, about 50 ms for one bubble.
    nonisolated static let bubble = dynamic(light: 0xEEF0F3, dark: 0x303238)
    static let error = dynamic(light: 0xCF222E, dark: 0xE06C75)
    static let succeeded = dynamic(light: 0x1A7F37, dark: 0x6AAB73)
    static let cardBackground = dynamic(light: 0xF6F8FA, dark: 0x26282C)
    static let cardBorder = dynamic(light: 0xD0D7DE, dark: 0x3D4046)
    static let inputBackground = dynamic(light: 0xFFFFFF, dark: 0x2B2D31)
    static let inputBorder = dynamic(light: 0xD0D7DE, dark: 0x45484E)
    static let separator = Theme.separator
    nonisolated static let codeBackground = dynamic(light: 0xF5F6F8, dark: 0x151619)
    nonisolated static let codeBorder = dynamic(light: 0xDFE2E7, dark: 0x34363C)
    /// A name or a path within a sentence.
    nonisolated static let inlineCode = dynamic(light: 0xA8301F, dark: 0xF2A38F)
    nonisolated static let inlineCodeBackground = dynamic(light: 0xF3F1F0, dark: 0x2B2A2C)
    nonisolated static let inlineCodeBorder = dynamic(light: 0xE2DEDC, dark: 0x3F3C3E)
    nonisolated static let added = dynamic(light: 0x1A7F37, dark: 0x7CC386)
    nonisolated static let removed = dynamic(light: 0xCF222E, dark: 0xEC8089)
    nonisolated static let link = dynamic(light: 0x0969DA, dark: 0x589DF6)
    nonisolated static let quoteBar = dynamic(light: 0xD0D7DE, dark: 0x4A4D54)

    nonisolated static let bodySize: CGFloat = 14
    nonisolated static let smallSize: CGFloat = 12

    // Computed, as NSFont is not Sendable: the markdown renderer also runs off the main thread.
    nonisolated static var body: NSFont { NSFont.systemFont(ofSize: bodySize) }
    nonisolated static var small: NSFont { NSFont.systemFont(ofSize: smallSize) }
    static let smallBold = NSFont.systemFont(ofSize: smallSize, weight: .semibold)
    static let title = NSFont.systemFont(ofSize: bodySize, weight: .semibold)

    nonisolated static func heading(_ level: Int) -> NSFont {
        NSFont.systemFont(ofSize: level == 1 ? 20 : level == 2 ? 17 : level == 3 ? 15 : bodySize, weight: .semibold)
    }

    nonisolated static func code(_ size: CGFloat = 12.5) -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Space between the pane's edge and the conversation.
    static let margin: CGFloat = 14
}
