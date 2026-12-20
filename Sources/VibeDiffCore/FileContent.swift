import Foundation

/// The lines of a file, indexed in O(1). Keeps one string plus line offsets instead of a string per line.
public struct TextLines: Equatable, Sendable {
    public let text: String
    private let starts: [UInt32]
    private let ends: [UInt32]

    public init(_ text: String) {
        // Offsetting a UTF-8 index is O(1) only on native, contiguous storage.
        var text = text
        text.makeContiguousUTF8()
        self.text = text
        var starts: [UInt32] = []
        var ends: [UInt32] = []
        text.withUTF8 { bytes in
            var lineStart = 0
            for (offset, byte) in bytes.enumerated() where byte == 0x0A {
                starts.append(UInt32(lineStart))
                ends.append(UInt32(offset > lineStart && bytes[offset - 1] == 0x0D ? offset - 1 : offset))
                lineStart = offset + 1
            }
            if lineStart < bytes.count {
                starts.append(UInt32(lineStart))
                ends.append(UInt32(bytes.count))
            }
        }
        self.starts = starts
        self.ends = ends
    }

    public var count: Int { starts.count }

    public subscript(line: Int) -> Substring {
        let utf8 = text.utf8
        return text[utf8.index(utf8.startIndex, offsetBy: Int(starts[line]))..<utf8.index(utf8.startIndex, offsetBy: Int(ends[line]))]
    }

    /// UTF-8 offset of the first byte of a line, for parsers that work on bytes.
    func byteOffset(ofLine line: Int) -> Int { Int(starts[line]) }

    /// UTF-8 offsets of a line, without its line break.
    func byteRange(ofLine line: Int) -> Range<Int> { Int(starts[line])..<Int(ends[line]) }
}

public enum FileContent: Equatable, Sendable {
    case text(TextLines), binary, tooLarge(bytes: Int), notAFile

    static let sizeLimit = 2 * 1024 * 1024

    public static func decode(_ data: Data) -> FileContent {
        if data.count > sizeLimit { return .tooLarge(bytes: data.count) }
        let bom = data.prefix(2)
        if bom.elementsEqual([0xFF, 0xFE]) || bom.elementsEqual([0xFE, 0xFF]) {
            if let string = String(data: data, encoding: .utf16) { return .text(TextLines(stripBOM(string))) }
            return .binary
        }
        if data.contains(0) { return .binary }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        if let string = Self.utf8(body) { return .text(TextLines(string)) }
        // Not UTF-8: Windows-1252 maps every byte except five, and Latin-1 covers those.
        let legacy = String(data: body, encoding: .windowsCP1252) ?? String(data: body, encoding: .isoLatin1) ?? ""
        return .text(TextLines(legacy))
    }

    /// Reads a regular file. A symlink, folder or other special file is `.notAFile`; the file is not followed.
    public static func load(_ url: URL) throws -> FileContent {
        // O_NONBLOCK keeps a FIFO from blocking the open.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if descriptor < 0 {
            if errno == ELOOP { return .notAFile }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFREG else { return .notAFile }
        if Int(info.st_size) > sizeLimit { return .tooLarge(bytes: Int(info.st_size)) }
        return decode(try handle.readToEnd() ?? Data())
    }

    private static func utf8(_ bytes: Data.SubSequence) -> String? {
        if #available(macOS 15, *) { return String(validating: bytes, as: UTF8.self) }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func stripBOM(_ string: String) -> String {
        string.unicodeScalars.first == "\u{FEFF}" ? String(string.unicodeScalars.dropFirst()) : string
    }
}
