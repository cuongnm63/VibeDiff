import Foundation

/// The `.env` files of a project, also those that git ignores.
enum EnvironmentFiles {
    private static let sizeLimit = 1_000_000

    /// Where a variable is set, from the folder of `path` up to `root`. The value is left out: it can be a secret, and these are shown in a list.
    static func places(of name: String, from path: String, in root: URL) -> [CodePlace] {
        var folder = (path as NSString).deletingLastPathComponent, places: [CodePlace] = []
        while true {
            let url = folder.isEmpty ? root : root.appendingPathComponent(folder)
            for file in ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter({ $0 == ".env" || $0.hasPrefix(".env.") }).sorted(by: comesFirst) {
                for line in lines(of: name, in: url.appendingPathComponent(file)) {
                    places.append(CodePlace(path: folder.isEmpty ? file : folder + "/" + file, line: line, text: name + "=\u{2026}"))
                }
            }
            if folder.isEmpty { return places }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    /// Examples hold no real values.
    private static func comesFirst(_ a: String, _ b: String) -> Bool {
        func isExample(_ name: String) -> Bool { ["example", "sample", "template"].contains { name.contains($0) } }
        return isExample(a) == isExample(b) ? a < b : isExample(b)
    }

    /// From 1.
    private static func lines(of name: String, in file: URL) -> [Int] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true, size.fileSize ?? 0 <= sizeLimit,
              let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap { index, line in
            var rest = line.drop { $0 == " " || $0 == "\t" }
            if rest.hasPrefix("export ") { rest = rest.dropFirst(7).drop { $0 == " " } }
            guard rest.hasPrefix(name) else { return nil }
            return rest.dropFirst(name.count).drop { $0 == " " }.first == "=" ? index + 1 : nil
        }
    }
}
