import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

@Suite(.serialized) @MainActor
struct BaselineTests {
    private func fields(of view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { fields(of: $0) }
    }

    private func leftText(_ controller: ProjectWindowController) -> [String] {
        fields(of: controller.changes.view).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    @Test func nothingChangedAndNothingCommittedIsJustEmpty() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.txt": []])
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.model.isWatching })
        await pump(0.3)
        #expect(leftText(controller).contains("No changes"))
    }

    @Test func aRepositoryWithoutCommitsExplainsItself() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.showsUnversioned = true
        fixture.git(["init", "-q", "-b", "main"])
        fixture.write("a.txt", "one\n")
        let controller = fixture.open(command: nil)
        let listed = await waitUntil { controller.model.files.count == 1 }
        #expect(listed, "git's error: \(controller.model.errorMessage ?? "none, so still waiting")")
    }
}
