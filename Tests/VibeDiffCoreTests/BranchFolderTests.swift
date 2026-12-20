import Foundation
import Testing
@testable import VibeDiffCore

struct BranchFolderTests {
    @Test func foldersFirstAndEverythingFromAToZ() {
        let names = ["zoo", "fix/b", "Main", "fix/a/10", "fix/a/9", "alpha", "fix/B2", "chore/x"]
        let tree = BranchFolder(of: names.map { Branch(name: $0, isRemote: false, date: .now) })
        #expect(tree.folders.map(\.name) == ["chore", "fix"] && tree.entries.map(\.name) == ["alpha", "Main", "zoo"] && tree.count == 8)
        let fix = tree.folders[1]
        #expect(fix.path == "fix/" && fix.count == 4 && fix.entries.map(\.name) == ["b", "B2"])
        #expect(fix.folders[0].path == "fix/a/" && fix.folders[0].entries.map(\.name) == ["9", "10"] && fix.folders[0].entries[0].branch.name == "fix/a/9")
        #expect(tree.contains { $0.name == "fix/a/9" } && !tree.contains { $0.name == "fix/a" })
        #expect(BranchFolder(of: []).count == 0)
    }
}
