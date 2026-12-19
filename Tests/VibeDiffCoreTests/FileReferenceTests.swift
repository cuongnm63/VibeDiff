import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct FileReferenceTests {
    @Test func findsFilesOfTheProjectAsProgramsPrintThem() throws {
        let folder = try TemporaryFolder()
        let root = folder.url.appendingPathComponent("shop"), web = root.appendingPathComponent("web")
        let files = FileManager.default
        try files.createDirectory(at: web.appendingPathComponent("my src"), withIntermediateDirectories: true)
        for name in ["shop/a.ts", "shop/web/a.ts", "shop/web/my src/b.ts", "shop/odd:3", "shop-old.ts"] {
            try Data().write(to: folder.url.appendingPathComponent(name))
        }
        try files.createSymbolicLink(at: folder.url.appendingPathComponent("link"), withDestinationURL: root)
        func find(_ text: String) -> String? {
            FileReference(text, root: root, folders: [web, root]).map { $0.path + ($0.line.map { " \($0)" } ?? "") }
        }
        #expect(find("a.ts") == "web/a.ts")
        #expect(find("./a.ts:42:7") == "web/a.ts 42")
        #expect(find("../a.ts:3:") == "a.ts 3")
        #expect(find("web/a.ts") == "web/a.ts")
        #expect(find("my src/b.ts:2") == "web/my src/b.ts 2")
        #expect(find("a.ts:5 was changed.") == "web/a.ts 5")
        #expect(find("odd:3") == "odd:3")
        #expect(find(root.path + "/a.ts:1") == "a.ts 1")
        #expect(find(folder.url.path + "/link/web/a.ts") == "web/a.ts")
        #expect(find("file://" + web.path + "/my%20src/b.ts") == "web/my src/b.ts")
        for text in ["", ":3", "web", "gone.ts", "../../shop-old.ts", folder.url.path + "/shop-old.ts", "/etc/hosts", "https://example.com/a.ts"] {
            #expect(find(text) == nil, "\(text)")
        }
    }

    @Test func knowsWhereAProcessWorks() {
        #expect(LiveProcesses.folder(of: getpid())?.path == FileManager.default.currentDirectoryPath)
        #expect(LiveProcesses.folder(of: 0) == nil)
    }
}
