// Draws the app icon. Usage: swift make-icon.swift <folder.iconset>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
}

/// The rounded square of macOS icons: its corners bend gradually, unlike those of a plain rounded rectangle.
func plate(_ rect: CGRect) -> CGPath {
    let r = rect.width * 0.225
    let path = CGMutablePath()
    for quarter in 0..<4 {
        let turn = CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: CGFloat(quarter) * .pi / 2)
        func p(_ fromRight: CGFloat, _ fromTop: CGFloat) -> CGPoint {
            CGPoint(x: rect.width / 2 - fromRight * r, y: rect.width / 2 - fromTop * r).applying(turn)
        }
        if quarter == 0 { path.move(to: p(0, 1.528665)) } else { path.addLine(to: p(0, 1.528665)) }
        path.addCurve(to: p(0.074911, 0.631494), control1: p(0, 1.088493), control2: p(0, 0.868407))
        path.addCurve(to: p(0.631494, 0.074911), control1: p(0.169060, 0.372824), control2: p(0.372824, 0.169060))
        path.addCurve(to: p(1.528665, 0), control1: p(0.868407, 0), control2: p(1.088493, 0))
    }
    path.closeSubpath()
    return path
}

/// A line of code as pieces (x, width, color); a band tints the whole row.
struct Row {
    var y: CGFloat
    var height: CGFloat
    var bar: CGFloat
    var band: (fill: UInt32, edge: UInt32)?
    var pieces: [(x: CGFloat, width: CGFloat, color: UInt32)]
}

let red: (UInt32, UInt32) = (0x8E2F3E, 0xFF6B78)
let green: (UInt32, UInt32) = (0x21784A, 0x4BDB7C)

/// Units are 1/1024 of the icon.
let detailed: [Row] = [
    Row(y: 216, height: 96, bar: 36, pieces: [(208, 108, 0xCF8E6D), (344, 260, 0xA9AEBA)]),
    Row(y: 312, height: 96, bar: 36, pieces: [(272, 150, 0x56A8F5), (450, 290, 0xA9AEBA)]),
    Row(y: 416, height: 96, bar: 36, band: red, pieces: [(272, 120, 0xFFB3BA), (420, 220, 0xFFB3BA)]),
    Row(y: 512, height: 96, bar: 36, band: green, pieces: [(272, 120, 0xA8F0C0), (420, 370, 0xA8F0C0)]),
    Row(y: 616, height: 96, bar: 36, pieces: [(272, 210, 0xA9AEBA), (510, 150, 0x2FBAA3)]),
    Row(y: 712, height: 96, bar: 36, pieces: [(208, 72, 0xA9AEBA)]),
]

/// Units are points at 32 pt; every edge is on a whole pixel there.
let simple: [Row] = [
    Row(y: 6, height: 2, bar: 2, pieces: [(7, 12, 0xA9AEBA)]),
    Row(y: 10, height: 6, bar: 2, band: red, pieces: [(7, 10, 0xFFC2C8)]),
    Row(y: 16, height: 6, bar: 2, band: green, pieces: [(7, 17, 0xB8F5CC)]),
    Row(y: 24, height: 2, bar: 2, pieces: [(7, 8, 0xA9AEBA)]),
]

/// Units are points at 16 pt, where macOS leaves a smaller margin.
let tiny: [Row] = [
    Row(y: 3, height: 1, bar: 1, pieces: [(3, 6, 0xA9AEBA)]),
    Row(y: 5, height: 3, bar: 1, band: red, pieces: [(3, 5, 0xFFC2C8)]),
    Row(y: 8, height: 3, bar: 1, band: green, pieces: [(3, 9, 0xB8F5CC)]),
    Row(y: 12, height: 1, bar: 1, pieces: [(3, 4, 0xA9AEBA)]),
]

func icon(points: Int, pixels: Int) -> CGImage {
    let isSmall = points <= 32
    let (rows, units, inset): ([Row], CGFloat, CGFloat) = switch points {
    case 16: (tiny, 16, 1)
    case 32: (simple, 32, 3)
    default: (detailed, 1024, 100)
    }
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / units
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)
    let frame = CGRect(x: inset, y: inset, width: units - 2 * inset, height: units - 2 * inset)
    let shape = plate(frame)

    if !isSmall {
        context.saveGState()
        // Shadows ignore the transform, so their size is in pixels.
        context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: color(0, 0.35))
        context.addPath(shape)
        context.setFillColor(color(0x202228))
        context.fillPath()
        context.restoreGState()
    }
    context.addPath(shape)
    context.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(0x363A45), color(0x191A1F)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 0, y: frame.minY), end: CGPoint(x: 0, y: frame.maxY), options: [])

    for row in rows {
        if let band = row.band {
            context.setFillColor(color(band.fill))
            context.fill(CGRect(x: frame.minX, y: row.y, width: frame.width, height: row.height))
            if !isSmall {
                context.setFillColor(color(band.edge))
                context.fill(CGRect(x: frame.minX, y: row.y, width: 28, height: row.height))
            }
        }
        for piece in row.pieces {
            let bar = CGRect(x: piece.x, y: row.y + (row.height - row.bar) / 2, width: piece.width, height: row.bar)
            context.setFillColor(color(piece.color))
            if pixels > 32 {
                context.addPath(CGPath(roundedRect: bar, cornerWidth: row.bar / 2, cornerHeight: row.bar / 2, transform: nil))
                context.fillPath()
            } else {
                context.fill(bar)
            }
        }
    }
    if !isSmall {
        context.addPath(shape)
        context.setStrokeColor(color(0xFFFFFF, 0.14))
        context.setLineWidth(6)
        context.strokePath()
    }
    return context.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    print("Usage: swift make-icon.swift <folder.iconset>")
    exit(1)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for (pixels, suffix) in [(points, ""), (points * 2, "@2x")] {
        let file = folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, icon(points: points, pixels: pixels), nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(file.path)") }
    }
}
