import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VibeDiffCore

/// An image of `width` by `height`, flat or full of noise, as a file of `type`.
func picture(_ width: Int, _ height: Int, noise: Bool = false, type: UTType = .png) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if noise, let pixels = context.data?.assumingMemoryBound(to: UInt8.self) {
        var seed: UInt32 = 7
        for index in 0..<(context.bytesPerRow * height) where index % 4 != 3 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[index] = 100 &+ UInt8(truncatingIfNeeded: seed >> 26)
        }
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

struct ChatImageTests {
    private func size(_ image: ChatImage) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    @Test func aSmallPictureIsSentAsItIs() throws {
        let data = picture(300, 200)
        let image = try #require(ChatImage(data: data, name: "Image 1"))
        #expect(image.data == data && image.mediaType == "image/png" && image.name == "Image 1")
        let jpeg = try #require(ChatImage(data: picture(300, 200, type: .jpeg), name: "photo.jpg"))
        #expect(jpeg.mediaType == "image/jpeg")
    }

    @Test func aLargePictureIsMadeSmaller() throws {
        let image = try #require(ChatImage(data: picture(4000, 1000), name: "wide"))
        #expect(size(image)! == (1568, 392) && image.mediaType == "image/png")
        // A photo would stay large as a PNG.
        let photo = try #require(ChatImage(data: picture(2400, 1800, noise: true), name: "noise"))
        #expect(photo.mediaType == "image/jpeg" && photo.data.count < ChatImage.largestFile && size(photo)! == (1568, 1176))
    }

    @Test func otherFormatsBecomePNG() throws {
        let image = try #require(ChatImage(data: picture(64, 64, type: .tiff), name: "copied"))
        #expect(image.mediaType == "image/png" && size(image)! == (64, 64))
    }

    @Test func notAPicture() {
        #expect(ChatImage(data: Data("hello".utf8), name: "x") == nil)
        #expect(ChatImage(data: Data(), name: "x") == nil)
    }

    @Test func aThumbnailIsSmall() throws {
        let image = try #require(ChatImage(data: picture(1000, 500), name: "x"))
        let thumbnail = try #require(image.thumbnail(longestSide: 80))
        #expect(thumbnail.width == 80 && thumbnail.height == 40)
    }

    @Test func goesAlongAsContentBlocksBeforeTheText() throws {
        let one = try #require(ChatImage(data: picture(10, 10), name: "Image 1"))
        let two = try #require(ChatImage(data: picture(20, 10, type: .jpeg), name: "Image 2"))
        let line = try OutgoingMessage.user("What is wrong here?", images: [one, two]).line()
        let value = try JSONDecoder().decode(JSONValue.self, from: line)
        let content = try #require(value["message"]?["content"]?.arrayValue)
        #expect(content.count == 3)
        #expect(content[0]["type"] == .string("image") && content[0]["source"]?["type"] == .string("base64"))
        #expect(content[0]["source"]?["media_type"] == .string("image/png"))
        #expect(content[0]["source"]?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) } == one.data)
        #expect(content[1]["source"]?["media_type"] == .string("image/jpeg"))
        #expect(content[2] == .object(["type": .string("text"), "text": .string("What is wrong here?")]))
        // Only pictures: no empty text.
        let alone = try JSONDecoder().decode(JSONValue.self, from: OutgoingMessage.user("", images: [one]).line())
        #expect(alone["message"]?["content"]?.arrayValue?.count == 1)
        // Without pictures the content stays a string, as recorded.
        let plain = try JSONDecoder().decode(JSONValue.self, from: OutgoingMessage.user("Hi").line())
        #expect(plain["message"]?["content"] == .string("Hi"))
    }

    @Test func picturesAreContextWithoutText() throws {
        let image = try #require(ChatImage(data: picture(10, 10), name: "Image 1"))
        let file = ChatContext.openFile(path: "src/cart.ts", isDeleted: false)
        #expect(ChatContext.image(image).title == "Image 1")
        #expect(ChatContext.append([.image(image)], to: "Look") == "Look")
        #expect(ChatContext.images(in: [file, .image(image)]) == [image])
        // A message of pictures alone still says which file is open, and comes off again as empty.
        let text = ChatContext.append([.image(image), file], to: "")
        #expect(text.hasPrefix("<ide_opened_file>") && ChatContext.stripped(from: text) == "")
    }
}
