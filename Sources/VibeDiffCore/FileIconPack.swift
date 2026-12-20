import CFileIcons
import Foundation

/// Which icon a file or a folder gets by its name, and the drawing of it. See `Resources/pack-file-icons.py`.
public final class FileIconPack {
    private struct Rules: Decodable {
        /// Priority and icon.
        let names: [String: [Int]], endings: [String: [Int]]
        let expressions: [Expression]
    }

    private struct Expression: Decodable {
        let pattern: String, priority: Int, icon: Int

        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            (pattern, priority, icon) = (try values.decode(String.self), try values.decode(Int.self), try values.decode(Int.self))
        }
    }

    private struct Index: Decodable {
        /// Where each one is, its length there, and its length unpacked.
        let icons: [[Int]]
        /// What some are on a dark background.
        let dark: [Int: Int]
        let files: Rules, folders: Rules
        let file: Int, folder: Int
    }

    /// Most important first.
    private struct Expressions {
        let all: [(priority: Int, icon: Int, hasPath: Bool, expression: NSRegularExpression)]

        init(_ rules: Rules) {
            all = rules.expressions.sorted { $0.priority > $1.priority }.compactMap { rule in
                (try? NSRegularExpression(pattern: "^(?:\(rule.pattern))$")).map { (rule.priority, rule.icon, rule.pattern.contains("/"), $0) }
            }
        }

        func icon(name: String, path: String, above priority: Int) -> Int? {
            let whole = "/" + path
            return all.prefix { $0.priority > priority }.first { rule in
                let text = rule.hasPath ? whole : name
                return rule.expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }?.icon
        }
    }

    private let index: Index
    private let icons: Data
    private let files: Expressions, folders: Expressions

    public init() {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: file_icons), count: file_icons_length, deallocator: .none)
        let length = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        // Written by us and part of the app: it can be read or the build is broken.
        index = try! JSONDecoder().decode(Index.self, from: Self.unpacked(data[8..<(8 + length)]))
        icons = data[(8 + length)...]
        files = Expressions(index.files)
        folders = Expressions(index.folders)
    }

    private static func unpacked(_ data: Data) -> Data { (try? (data as NSData).decompressed(using: .zlib) as Data) ?? Data() }

    public func file(_ path: String) -> Int { icon(path, index.files, files) ?? index.file }

    /// The number after it is the same folder opened.
    public func folder(_ path: String, isOpen: Bool) -> Int { (icon(path, index.folders, folders) ?? index.folder) + (isOpen ? 1 : 0) }

    private func icon(_ path: String, _ rules: Rules, _ expressions: Expressions) -> Int? {
        let name = (path as NSString).lastPathComponent
        // `CLAUDE.md` and `Claude.md` are `claude.md`.
        var best = rules.names[name] ?? rules.names[name.lowercased()]
        // The longest ending comes first, and one as important as another has to be longer.
        for start in name.indices {
            if let found = rules.endings[String(name[start...])], found[0] > best?[0] ?? -1 { best = found }
        }
        return expressions.icon(name: name, path: path, above: best?[0] ?? -1) ?? best?[1]
    }

    /// An SVG image.
    public func drawing(_ icon: Int, onDark: Bool) -> Data {
        let place = index.icons[onDark ? index.dark[icon] ?? icon : icon], start = icons.startIndex + place[0]
        return Self.unpacked(icons[start..<(start + place[1])])
    }

    var count: Int { index.icons.count }
}
