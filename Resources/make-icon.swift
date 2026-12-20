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

/// A speech bubble with a line that goes and one that comes.
struct Drawing {
    /// The length of a side of the icon, and the room around the plate.
    var units: CGFloat, inset: CGFloat
    var bubble: CGRect, radius: CGFloat
    /// Where it leaves the bubble at the left, its tip, and where it comes back.
    var tail: [CGPoint], tipRadius: CGFloat
    var removed: CGRect, added: CGRect
}

let detailed = Drawing(units: 1024, inset: 100, bubble: CGRect(x: 222, y: 254, width: 580, height: 430), radius: 124,
                       tail: [CGPoint(x: 348, y: 640), CGPoint(x: 348, y: 808), CGPoint(x: 528, y: 660)], tipRadius: 22,
                       removed: CGRect(x: 318, y: 372, width: 232, height: 70), added: CGRect(x: 318, y: 496, width: 388, height: 70))

/// Units are points at 32 pt; every line is on whole pixels there.
let simple = Drawing(units: 32, inset: 3, bubble: CGRect(x: 7, y: 8, width: 18, height: 13), radius: 4,
                     tail: [CGPoint(x: 10, y: 20), CGPoint(x: 10, y: 25), CGPoint(x: 15.5, y: 20)], tipRadius: 0.5,
                     removed: CGRect(x: 10, y: 11, width: 7, height: 2), added: CGRect(x: 10, y: 16, width: 12, height: 2))

/// Units are points at 16 pt, where macOS leaves a smaller margin.
let tiny = Drawing(units: 16, inset: 1, bubble: CGRect(x: 3, y: 4, width: 10, height: 7), radius: 2,
                   tail: [CGPoint(x: 5, y: 10), CGPoint(x: 5, y: 13), CGPoint(x: 8, y: 10)], tipRadius: 0.2,
                   removed: CGRect(x: 5, y: 6, width: 4, height: 1), added: CGRect(x: 5, y: 8, width: 6, height: 1))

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
    context.setFillColor(color(0x5540EA))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(0x7386FF), color(0x5A45F0), color(0x4527D6)] as CFArray, locations: [0, 0.55, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 0, y: frame.minY), end: CGPoint(x: 0, y: frame.maxY), options: [])

    let bubble = CGMutablePath()
    bubble.move(to: drawing.tail[0])
    bubble.addArc(tangent1End: drawing.tail[1], tangent2End: drawing.tail[2], radius: drawing.tipRadius)
    bubble.addLine(to: drawing.tail[2])
    bubble.closeSubpath()
    let body = CGPath(roundedRect: drawing.bubble, cornerWidth: drawing.radius, cornerHeight: drawing.radius, transform: nil)
    shadow(14, 40, color(0x1B0A6B, 0.42))
    context.addPath(body.union(bubble))
    context.setFillColor(color(0xFFFFFF))
    context.fillPath()
    context.restoreGState()

    for (line, fill) in [(drawing.removed, 0xF4505F), (drawing.added, 0x1FB25F)] as [(CGRect, UInt32)] {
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
