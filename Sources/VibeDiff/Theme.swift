import AppKit
import VibeDiffCore

/// Every color and font of the code pane, for light and dark.
enum Theme {
    nonisolated private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    nonisolated private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    nonisolated static let text = dynamic(light: 0x1F2328, dark: 0xBCBEC4)
    static let background = dynamic(light: 0xFFFFFF, dark: 0x191A1C)
    /// Around the panes, as WebStorm's Islands.
    static let frame = dynamic(light: 0xE9EBF0, dark: 0x26282C)
    /// A thread within what a review says.
    static let threadCard = dynamic(light: 0xFFFFFF, dark: 0x1F2023)
    /// Below the tabs and the path.
    static let hairline = dynamic(light: 0xE6E8EC, dark: 0x26282B)
    static let rowSelection = dynamic(light: 0xD4E2FF, dark: 0x2E436E)
    static let stripSelection = dynamic(light: 0xD3D6DC, dark: 0x43454A)
    /// The tab that is shown: of the files, and of the chats and terminals.
    static let fileTab = dynamic(light: 0xE0EAFF, dark: 0x233558)
    static let fileTabEdge = dynamic(light: 0xA9C3F7, dark: 0x35538F)
    static let plainTab = dynamic(light: 0xF0F1F4, dark: 0x26282C)
    static let plainTabEdge = dynamic(light: 0xD0D3D9, dark: 0x43454A)
    /// What can be chosen in a sheet.
    static let field = dynamic(light: 0xF7F8FA, dark: 0x222427)
    static let fieldHovered = dynamic(light: 0xEDEFF3, dark: 0x2D3034)
    static let gutterText = dynamic(light: 0x9AA0A6, dark: 0x6F737A)
    static let addedRow = dynamic(light: 0xE3F4E6, dark: 0x233A2B)
    static let removedRow = dynamic(light: 0xFBE3E4, dark: 0x432A2E)
    static let addedInline = dynamic(light: 0xA6E0B3, dark: 0x155031)
    static let removedInline = dynamic(light: 0xFBBABF, dark: 0x7B2636)
    static let fillerRow = dynamic(light: 0xECEEF1, dark: 0x121314)
    static let foldRow = dynamic(light: 0xF1F3F5, dark: 0x25272B)
    /// Behind what a collapsed block shows; it has to stand out on every kind of row.
    static let collapsed = dynamic(light: 0xE4E7EB, dark: 0x393B40)
    static let selection = dynamic(light: 0xB7D4F7, dark: 0x2F4F86)
    /// Beside the lines of a whole file, as in WebStorm.
    static let addedBar = dynamic(light: 0x4CA75B, dark: 0x549159)
    static let changedBar = dynamic(light: 0x3574F0, dark: 0x4F84E0)
    static let addedMark = dynamic(light: 0x1A7F37, dark: 0x6AAB73)
    static let removedMark = dynamic(light: 0xCF222E, dark: 0xE06C75)
    static let inactiveSelection = dynamic(light: 0xDADDE1, dark: 0x3A3C41)
    static let changeBar = NSColor.controlAccentColor
    static let changeBarInactive = dynamic(light: 0xA9AEB5, dark: 0x5C6067)
    static let separator = dynamic(light: 0xDADDE1, dark: 0x393B40)

    /// The file colors of WebStorm's new interface (IntelliJ's `FILESTATUS_` values).
    static let modifiedFile = dynamic(light: 0x0033B3, dark: 0x70AEFF)
    static let addedFile = dynamic(light: 0x067D17, dark: 0x73BD79)
    static let untrackedFile = dynamic(light: 0xB23247, dark: 0xE88F89)
    static let deletedFile = dynamic(light: 0x6C707E, dark: 0x6F737A)
    static let conflictedFile = dynamic(light: 0xDE1B2E, dark: 0xDE6A66)

    /// Matches of a search in the file. The edges carry the contrast: no single fill stands out on red, green and the selection.
    /// There is something to pull.
    static let news = dynamic(light: 0xB25A00, dark: 0xF0A045)
    static let match = dynamic(light: 0xFFE48A, dark: 0x544312)
    static let matchEdge = dynamic(light: 0x8F6200, dark: 0xC99A2E)
    static let currentMatch = dynamic(light: 0xFFC266, dark: 0x653C08)
    static let currentMatchEdge = dynamic(light: 0x1F2328, dark: 0xFFE9B0)
    /// Below white text.
    static let claudeButton = dynamic(light: 0x2F65D9, dark: 0x3466D3)
    static let commentMark = dynamic(light: 0x2F6FDE, dark: 0x4C8DFF)
    static let link = dynamic(light: 0x0033B3, dark: 0x70AEFF)
    /// The name of what nothing uses.
    static let unused = dynamic(light: 0x8C8F96, dark: 0x6F737A)
    /// Behind code in a list, below the pointer.
    static let hoveredCode = dynamic(light: 0xE6EBF3, dark: 0x2F3238)
    static let caretRow = dynamic(light: 0xF3F6FC, dark: 0x202227)
    static let markedLine = dynamic(light: 0xFFF1BF, dark: 0x3B3620)

    nonisolated static let keyword = dynamic(light: 0x0033B3, dark: 0xCF8E6D)
    nonisolated static let string = dynamic(light: 0x067415, dark: 0x6CAD75)
    nonisolated static let number = dynamic(light: 0x1750EB, dark: 0x2CAEBA)
    nonisolated static let comment = dynamic(light: 0x707070, dark: 0x8E929A)
    nonisolated static let function = dynamic(light: 0x00627A, dark: 0x56A8F5)
    nonisolated static let type = dynamic(light: 0x006F6F, dark: 0x2FBAA3)
    nonisolated static let property = dynamic(light: 0x871094, dark: 0xCB86C0)
    nonisolated static let tag = dynamic(light: 0x0030B3, dark: 0xD5B778)
    nonisolated static let attribute = dynamic(light: 0x174AD4, dark: 0xBABABA)

    /// The color of a syntax token; nil for the kinds that use the normal text color.
    nonisolated static func color(for kind: TokenKind) -> NSColor? {
        switch kind {
        case .keyword: keyword
        case .string: string
        case .number: number
        case .comment: comment
        case .function: function
        case .type: type
        case .property, .constant: property
        case .tag: tag
        case .attribute: attribute
        case .variable, .operator, .punctuation: nil
        }
    }

    static let fontSize: CGFloat = 14
    static let lineHeight: CGFloat = 21

    static func codeFont() -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: fontSize)
            ?? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }
}
