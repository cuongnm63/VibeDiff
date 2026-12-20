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

    private func items() -> [NSMenuItem] {
        NSApp.mainMenu!.items.compactMap(\.submenu).flatMap(\.items).filter { $0.action == #selector(ProjectWindowController.chooseBaseline(_:)) }
    }

    @Test func aCommitLeadsToSinceOpened() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.txt": [10]])
        let controller = fixture.open(command: nil)
        let control = controller.baselineControl
        #expect(control.itemTitles == ["Uncommitted", "Since Opened"] && control.indexOfSelectedItem == 0 && control.title == "Uncommitted")
        let width = control.fittingSize.width
        #expect(controller.window?.toolbar?.items.contains { $0.view === control } == true)
        #expect(await waitUntil { controller.model.files.count == 1 })
        guard case .commit(let commit)? = controller.model.openedRevision else { Issue.record("no commit at opening"); return }
        #expect(control.toolTip?.contains(commit.prefix(7)) == true)
        // The open menu names the commit; the closed control stays short.
        #expect(control.itemTitles == ["Uncommitted", "Since Opened (\(commit.prefix(7)))"] && control.fittingSize.width == width)

        fixture.git(["commit", "-q", "-a", "-m", "done"])
        #expect(await waitUntil { controller.model.files.isEmpty })
        #expect(leftText(controller).contains { $0.contains("Since Opened") })

        control.selectItem(at: 1)
        _ = control.sendAction(control.action, to: control.target)
        #expect(await waitUntil { controller.model.files.map(\.path) == ["a.txt"] && !controller.code.codeView.rows.isEmpty })
        #expect(!leftText(controller).contains { $0.contains("Choose") })
        #expect(control.title == "Since Opened" && control.item(at: 1)?.state == .on && control.fittingSize.width == width)
        _ = Keyboard(controller)
        let states = items().map { item in
            #expect(controller.validateMenuItem(item) && item.keyEquivalent.isEmpty)
            return item.state
        }
        #expect(states == [.off, .on])

        controller.chooseBaseline(items()[0])
        #expect(control.indexOfSelectedItem == 0 && controller.model.baseline == .uncommitted)
        #expect(await waitUntil { controller.model.files.isEmpty })

        // The choice belongs to one window and is not stored.
        controller.chooseBaseline(items()[1])
        #expect(fixture.open(command: nil).model.baseline == .uncommitted)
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
        #expect(controller.baselineControl.toolTip?.contains("no commit") == true)
        #expect(controller.baselineControl.itemTitles[1] == "Since Opened (no commit yet)")
    }
}
