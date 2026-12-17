import AppKit

/// Every color and font of the code pane, for light and dark.
enum Theme {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static let text = dynamic(light: 0x1F2328, dark: 0xBCBEC4)
    static let background = dynamic(light: 0xFFFFFF, dark: 0x1E1F22)
    static let gutterText = dynamic(light: 0x9AA0A6, dark: 0x6F737A)
    static let addedRow = dynamic(light: 0xE3F4E6, dark: 0x233A2B)
    static let removedRow = dynamic(light: 0xFBE3E4, dark: 0x432A2E)
    static let foldRow = dynamic(light: 0xF1F3F5, dark: 0x2A2C30)
    static let selection = dynamic(light: 0xB7D4F7, dark: 0x2F4F86)
    static let addedMark = dynamic(light: 0x1A7F37, dark: 0x6AAB73)
    static let removedMark = dynamic(light: 0xCF222E, dark: 0xE06C75)
    static let separator = dynamic(light: 0xDADDE1, dark: 0x393B40)

    static let fontSize: CGFloat = 13
    static let lineHeight: CGFloat = 18

    static func codeFont() -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: fontSize)
            ?? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }
}
