import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture that goes along with a message, as a file the Messages API takes and no larger than Claude looks at.
public struct ChatImage: Equatable, Sendable {
    public let name: String
    public let mediaType: String
    public let data: Data

    /// Claude scales larger pictures down to about this anyway.
    static let longestSide = 1568
    /// Larger PNGs, mostly photos, become JPEGs, which keeps messages and the transcript small.
    static let largestPNG = 1_000_000
    /// The API takes 5 MB of base64.
    static let largestFile = 3_750_000
    private static let sentAsTheyAre = [UTType.png: "image/png", .jpeg: "image/jpeg", .gif: "image/gif", .webP: "image/webp"]

    public init?(data: Data, name: String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        self.name = name
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let isUpright = (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        if let type, let mediaType = Self.sentAsTheyAre[type], isUpright, max(width, height) <= Self.longestSide, data.count <= Self.largestPNG {
            self.mediaType = mediaType
            self.data = data
            return
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Self.longestSide, max(width, height)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let png = Self.encode(image, as: .png)
        else { return nil }
        if png.count <= Self.largestPNG {
            (mediaType, self.data) = ("image/png", png)
        } else if let flat = Self.onWhite(image),
                  let jpeg = [0.85, 0.6, 0.35].lazy.compactMap({ Self.encode(flat, as: .jpeg, quality: $0) }).first(where: { $0.count <= Self.largestFile }) {
            (mediaType, self.data) = ("image/jpeg", jpeg)
        } else {
            return nil
        }
    }

    /// For the input: a small copy, so a large picture is not kept decoded on screen.
    public func thumbnail(longestSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// An image content block of the Messages API.
    var block: JSONValue {
        .object([
            "type": .string("image"),
            "source": .object(["type": .string("base64"), "media_type": .string(mediaType), "data": .string(data.base64EncodedString())]),
        ])
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// A JPEG has no transparency: what is clear would turn black.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }
}
