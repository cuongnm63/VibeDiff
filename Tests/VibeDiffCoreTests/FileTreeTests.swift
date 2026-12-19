import Foundation
import Testing
@testable import VibeDiffCore

@Suite struct FileTreeTests {
    private func tree(_ paths: [String]) -> FileTree { FileTree(Data(paths.flatMap { Array($0.utf8) + [0] })) }
    private func shown(_ tree: FileTree, _ folder: String = "") -> [String] { tree.entries(in: folder).map { $0.name + ($0.isFolder ? "/" : "") } }

    @Test func foldersComeFirstAndCaseDoesNotCount() {
        // "src-x" and "src.ts" sort between "src" and "src/" by their bytes.
        let tree = tree(["src/b.ts", "README.md", "src-x/a", "src.ts", "Zed/a", "src/Auth/deep/x.ts", "src/a.ts", "alpha.ts", "srd"])
        #expect(shown(tree) == ["src/", "src-x/", "Zed/", "alpha.ts", "README.md", "src.ts", "srd"])
        #expect(shown(tree, "src") == ["Auth/", "a.ts", "b.ts"])
        #expect(shown(tree, "src/Auth") == ["deep/"])
        #expect(shown(tree, "src/Auth/deep") == ["x.ts"])
        #expect(shown(tree, "sr").isEmpty && shown(tree, "nothing").isEmpty && shown(self.tree([])).isEmpty)
        #expect(tree.count == 9)
    }

    @Test func deletedFilesAndTheirFoldersAreGone() {
        let data = Data("a/x\0a/y\0b/z\0c\0".utf8)
        let tree = FileTree(data, without: ["b/z", "a/x", "nothing"])
        #expect(shown(tree) == ["a/", "c"] && shown(tree, "a") == ["y"])
    }

    @Test func aRepositoryInsideIsNoFile() {
        #expect(shown(tree(["vendor/inner/", "a"])) == ["a"])
    }

    @Test func aHundredThousandFilesOpenQuickly() {
        let paths = (0..<100_000).map { "packages/p\($0 / 100)/src/file-\($0).ts" }.shuffled()
        let big = tree(paths)
        let start = ContinuousClock.now
        #expect(big.entries(in: "packages").count == 1_000)
        #expect(big.entries(in: "packages/p500/src").count == 100)
        #expect(ContinuousClock.now - start < .milliseconds(200))
    }

    @Test func gitListsTrackedAndNewFilesButNotIgnoredOnes() async throws {
        let repo = try TemporaryRepo()
        try repo.write(".gitignore", "*.log\n")
        try repo.write("src/thư mục/a.ts")
        try repo.commitAll()
        try repo.write("new.ts")
        try repo.write("debug.log")
        try repo.write("gone.ts")
        try repo.write("old.ts", "a text that git finds again\n")
        try repo.commitAll()
        try repo.remove("gone.ts")
        // Moved by hand: git reports one renamed file and still lists the old name.
        try FileManager.default.moveItem(at: repo.url("old.ts"), to: repo.url("new.ts2"))
        try repo.git("add", "new.ts2")
        let tree = try await GitClient.open(repo.root).fileTree()
        #expect(shown(tree) == ["src/", ".gitignore", "new.ts", "new.ts2"])
        #expect(shown(tree, "src/thư mục") == ["a.ts"])
    }
}

@Suite struct ChangeTreeTests {
    private func file(_ path: String) -> ChangedFile { ChangedFile(path: path, status: .modified) }

    @Test func foldersThenFilesInTheOrderOnScreen() {
        let tree = ChangeFolder.tree(of: ["b.ts", "A.ts", "src/x.ts", "src/auth/y.ts", "src-x/z.ts"].map(file))
        #expect(tree.allFiles.map(\.path) == ["src/auth/y.ts", "src/x.ts", "src-x/z.ts", "A.ts", "b.ts"])
        #expect(tree.count == 5 && tree.folders.map(\.name) == ["src", "src-x"] && tree.folders[0].count == 2)
    }

    @Test func everyFolderIsKeptAsInTheProject() {
        let tree = ChangeFolder.tree(of: ["a/b/c/x.ts", "a/b/c/d/y.ts"].map(file))
        var folders: [ChangeFolder] = [], next = tree.folders
        while let folder = next.first {
            folders.append(folder)
            next = folder.folders
        }
        #expect(folders.map(\.name) == ["a", "b", "c", "d"] && folders.map(\.path) == ["a", "a/b", "a/b/c", "a/b/c/d"])
        #expect(folders.map(\.count) == [2, 2, 2, 1])
        #expect(ChangeFolder.tree(of: []) == .empty)
    }
}
