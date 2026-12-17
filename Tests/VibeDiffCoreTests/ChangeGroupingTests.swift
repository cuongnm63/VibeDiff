import Testing
@testable import VibeDiffCore

@Suite struct ChangeGroupingTests {
    private func file(_ path: String, _ status: ChangedFile.Status = .modified, oldPath: String? = nil) -> ChangedFile {
        ChangedFile(path: path, oldPath: oldPath, status: status)
    }

    private func titles(_ groups: [ChangeGroup]) -> [String] { groups.map(\.title) }

    @Test func rootFilesComeFirstUnderTheRepositoryName() {
        let groups = ChangeGrouping.group([file("src/a.ts"), file("README.md"), file("a.txt")], rootName: "app")
        #expect(titles(groups) == ["app", "src"])
        #expect(groups[0].files.map(\.path) == ["a.txt", "README.md"])
    }

    @Test func subfolderFilesStayTogether() {
        let groups = ChangeGrouping.group(
            [file("src/a.ts"), file("src/auth/x.ts"), file("src/b.ts")], rootName: "app")
        #expect(titles(groups) == ["src", "src/auth"])
        #expect(groups[0].files.map(\.path) == ["src/a.ts", "src/b.ts"])
        #expect(groups[1].files.map(\.path) == ["src/auth/x.ts"])
    }

    @Test func orderIgnoresCase() {
        let groups = ChangeGrouping.group([file("Zed/b.ts"), file("alpha/B.ts"), file("alpha/a.ts"), file("Beta/c.ts")], rootName: "app")
        #expect(titles(groups) == ["alpha", "Beta", "Zed"])
        #expect(groups[0].files.map(\.path) == ["alpha/a.ts", "alpha/B.ts"])
    }

    @Test func orderIsStableWhenOnlyCaseDiffers() {
        let first = ChangeGrouping.group([file("a/X.ts"), file("a/x.ts")], rootName: "app")
        let second = ChangeGrouping.group([file("a/x.ts"), file("a/X.ts")], rootName: "app")
        #expect(first == second)
    }

    @Test func noFilesMeansNoGroups() {
        #expect(ChangeGrouping.group([], rootName: "app").isEmpty)
    }

    @Test func noRootFilesMeansNoRootGroup() {
        #expect(titles(ChangeGrouping.group([file("src/a.ts")], rootName: "app")) == ["src"])
    }

    @Test func renamedFileIsGroupedByItsNewPath() {
        let groups = ChangeGrouping.group([file("new/a.ts", .renamed, oldPath: "old/a.ts")], rootName: "app")
        #expect(titles(groups) == ["new"])
    }
}
