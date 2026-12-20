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

/// An editor with a line that goes and one that comes, which is a speech bubble too.
struct Drawing {
    /// The length of a side of the icon, and the room around the plate.
    var units: CGFloat, inset: CGFloat
    var window: CGRect, radius: CGFloat
    /// Where it leaves the window at the left, its tip, and where it comes back.
    var tail: [CGPoint], tipRadius: CGFloat
    var titleHeight: CGFloat, dots: [CGRect]
    /// The first of the two rows.
    var row: CGRect
    var removed: CGRect, added: CGRect
}

let detailed = Drawing(units: 1024, inset: 100, window: CGRect(x: 186, y: 226, width: 652, height: 474), radius: 96,
                       tail: [CGPoint(x: 318, y: 660), CGPoint(x: 318, y: 850), CGPoint(x: 516, y: 680)], tipRadius: 22,
                       titleHeight: 116, dots: [0, 1, 2].map { CGRect(x: 244 + $0 * 66, y: 262, width: 44, height: 44) }, row: CGRect(x: 186, y: 372, width: 652, height: 126),
                       removed: CGRect(x: 244, y: 410, width: 270, height: 50), added: CGRect(x: 244, y: 536, width: 430, height: 50))

/// Units are points at 32 pt; every line is on whole pixels there.
let simple = Drawing(units: 32, inset: 3, window: CGRect(x: 6, y: 7, width: 20, height: 15), radius: 4,
                     tail: [CGPoint(x: 10, y: 21), CGPoint(x: 10, y: 26.5), CGPoint(x: 16, y: 21)], tipRadius: 0.5,
                     titleHeight: 4, dots: [0, 1, 2].map { CGRect(x: 9 + $0 * 3, y: 8, width: 2, height: 2) }, row: CGRect(x: 6, y: 11, width: 20, height: 4),
                     removed: CGRect(x: 9, y: 12, width: 8, height: 2), added: CGRect(x: 9, y: 16, width: 13, height: 2))

/// Units are points at 16 pt, where macOS leaves a smaller margin.
let tiny = Drawing(units: 16, inset: 1, window: CGRect(x: 3, y: 3, width: 10, height: 9), radius: 2,
                   tail: [CGPoint(x: 5, y: 11), CGPoint(x: 5, y: 14), CGPoint(x: 8, y: 11)], tipRadius: 0.2,
                   titleHeight: 2, dots: [], row: CGRect(x: 3, y: 5, width: 10, height: 3),
                   removed: CGRect(x: 5, y: 6, width: 4, height: 1), added: CGRect(x: 5, y: 9, width: 6, height: 1))

func icon(points: Int, pixels: Int) -> CGImage {
    let drawing = points == 16 ? tiny : points == 32 ? simple : detailed, isSmall = points <= 32
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / drawing.units, side = drawing.units - 2 * drawing.inset
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)
    let frame = CGRect(x: drawing.inset, y: drawing.inset, width: side, height: side), shape = plate(frame)
    /// Shadows ignore the transform, so their size is in pixels.
    func shadow(_ offset: CGFloat, _ blur: CGFloat, _ shade: CGColor) {
        if !isSmall { context.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale, color: shade) }
    }

    context.saveGState()
    shadow(10, 24, color(0, 0.35))
    context.addPath(shape)
    context.setFillColor(color(0xE468B8))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(0xFF8FB0), color(0xC53BDD)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 0, y: frame.minY), end: CGPoint(x: 0, y: frame.maxY), options: [])

    let tail = CGMutablePath()
    tail.move(to: drawing.tail[0])
    tail.addArc(tangent1End: drawing.tail[1], tangent2End: drawing.tail[2], radius: drawing.tipRadius)
    tail.addLine(to: drawing.tail[2])
    tail.closeSubpath()
    let window = CGPath(roundedRect: drawing.window, cornerWidth: drawing.radius, cornerHeight: drawing.radius, transform: nil).union(tail)
    context.saveGState()
    shadow(16, 44, color(0x4A0A5C, 0.4))
    context.addPath(window)
    context.setFillColor(color(0xFFFFFF))
    context.fillPath()
    context.restoreGState()

    context.addPath(window)
    context.clip()
    for (area, fill) in [(CGRect(origin: drawing.window.origin, size: CGSize(width: drawing.window.width, height: drawing.titleHeight)), 0xECEEF3),
                         (drawing.row, 0xFFDADF), (drawing.row.offsetBy(dx: 0, dy: drawing.row.height), 0xCDF5DC)] as [(CGRect, UInt32)] {
        context.setFillColor(color(fill))
        context.fill(area)
    }
    context.restoreGState()

    let fills: [UInt32] = [0xF04A5B, 0x1FAE5B, 0xFF5F57, 0xFEBC2E, 0x28C840]
    for (line, fill) in zip([drawing.removed, drawing.added] + drawing.dots, fills) {
        context.setFillColor(color(fill))
        // Round ends need more pixels than there are.
        if pixels > 32 { context.addPath(CGPath(roundedRect: line, cornerWidth: line.height / 2, cornerHeight: line.height / 2, transform: nil)) } else { context.addRect(line) }
        context.fillPath()
    }
    if !isSmall {
        context.addPath(plate(frame.insetBy(dx: 3, dy: 3)))
        context.setStrokeColor(color(0xFFFFFF, 0.22))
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
