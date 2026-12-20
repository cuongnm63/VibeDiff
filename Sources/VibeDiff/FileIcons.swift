import AppKit
import VibeDiffCore

/// What a list shows in front of a name.
enum FileIcon: Equatable {
    case file(String)
    case folder(String, isOpen: Bool)
}

/// The icons of files and folders, each drawn once as a small bitmap when it is first needed.
enum FileIcons {
    static let size: CGFloat = 16
    private static let pack = FileIconPack()
    private static var images: [Int: NSImage] = [:]
    private static var numbers: [String: Int] = [:]
    private static let remembered = 5_000

    static func image(_ icon: FileIcon) -> NSImage {
        let key = switch icon {
        case .file(let path): path
        case .folder(let path, let isOpen): path + (isOpen ? "//" : "/")
        }
        let number: Int
        if let known = numbers[key] { number = known } else {
            number = switch icon {
            case .file(let path): pack.file(path)
            case .folder(let path, let isOpen): pack.folder(path, isOpen: isOpen)
            }
            if numbers.count >= remembered { numbers = [:] }
            numbers[key] = number
        }
        if let known = images[number] { return known }
        let image = draw(number)
        images[number] = image
        return image
    }

    static func image(of path: String) -> NSImage { image(.file(path)) }

    private static func draw(_ number: Int) -> NSImage {
        let size = NSSize(width: size, height: size)
        let drawings = [false, true].map { bitmap(NSImage(data: pack.drawing(number, onDark: $0)), size) }
        // Asked again in another appearance.
        let image = NSImage(size: size, flipped: false) { rect in
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            drawings[isDark ? 1 : 0]?.draw(in: rect)
            return true
        }
        return image
    }

    private static func bitmap(_ image: NSImage?, _ size: NSSize) -> NSBitmapImageRep? {
        let scale = 2
        guard let image, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        return rep
    }
}
