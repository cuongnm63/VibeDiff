import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// Makes the still picture and the GIF of a clip:
// swift website/encode.swift <clip.mp4> <still.png> <seconds of the still> [<clip.gif> <width>]

let arguments = CommandLine.arguments
let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: arguments[1])))
generator.requestedTimeToleranceBefore = .zero
generator.requestedTimeToleranceAfter = .zero

func frame(at seconds: Double) async -> CGImage? {
    try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
}

let still = await frame(at: Double(arguments[3])!)!
try NSBitmapImageRep(cgImage: still).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
guard arguments.count > 5 else { exit(0) }

let rate = 12.0, width = Int(arguments[5])!, height = width * still.height / still.width
let length = try await generator.asset.load(.duration).seconds

func pixels(_ image: CGImage) -> [UInt32] {
    var data = [UInt32](repeating: 0, count: width * height)
    let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return data
}

func differ(_ a: UInt32, _ b: UInt32) -> Bool {
    stride(from: 0, to: 24, by: 8).contains { abs(Int(a >> $0 & 255) - Int(b >> $0 & 255)) > 4 }
}

// Only what changed is drawn again: the rest of a frame is transparent.
var shown: [UInt32] = [], frames: [(image: [UInt32], count: Int)] = []
for index in 0..<Int(length * rate) {
    guard let image = await frame(at: Double(index) / rate) else { continue }
    let now = pixels(image)
    guard !shown.isEmpty else {
        (shown, frames) = (now, [(now, 1)])
        continue
    }
    var change = [UInt32](repeating: 0, count: now.count), isSame = true
    for pixel in now.indices where differ(now[pixel], shown[pixel]) {
        change[pixel] = now[pixel]
        shown[pixel] = now[pixel]
        isSame = false
    }
    if isSame { frames[frames.count - 1].count += 1 } else { frames.append((change, 1)) }
}
frames[frames.count - 1].count += Int(rate)

let gif = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[4]) as CFURL, UTType.gif.identifier as CFString, frames.count, nil)!
CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
for var (image, count) in frames {
    let context = CGContext(data: &image, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    CGImageDestinationAddImage(gif, context.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: Double(count) / rate]] as CFDictionary)
}
guard CGImageDestinationFinalize(gif) else { fatalError("The GIF could not be written") }

// ImageIO clears each frame before the next one; these build on each other.
var bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: arguments[4])))
func table(_ packed: UInt8) -> Int { packed & 0x80 == 0 ? 0 : 3 << (Int(packed & 7) + 1) }
func skipBlocks(_ start: Int) -> Int {
    var place = start
    while bytes[place] != 0 { place += Int(bytes[place]) + 1 }
    return place + 1
}
var place = 13 + table(bytes[10])
while bytes[place] != 0x3B {
    if bytes[place] == 0x21 {
        if bytes[place + 1] == 0xF9 { bytes[place + 3] = bytes[place + 3] & ~0x1C | 0x04 }
        place = skipBlocks(place + 2)
    } else {
        place = skipBlocks(place + 10 + table(bytes[place + 9]) + 1)
    }
}
try Data(bytes).write(to: URL(fileURLWithPath: arguments[4]))
