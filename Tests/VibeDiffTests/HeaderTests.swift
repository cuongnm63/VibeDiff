import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct HeaderTests {
    private func opened(_ fixture: WindowFixture, command: String? = nil, chat: @escaping ClaudeLaunch.Launcher = WindowFixture.noClaude) -> ProjectWindowController {
        fixture.makeRepo(changing: ["a.txt": [3]])
        fixture.git(["commit", "-q", "-a", "-m", "second"])
        fixture.git(["branch", "other"])
        let controller = fixture.open(command: command, chat: chat)
        // Never the user's login shell.
        controller.model.switchEnvironment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"] }
        return controller
    }

    private func chooseOther(_ controller: ProjectWindowController) async throws {
        #expect(await waitUntil { controller.model.head == .branch("main") })
        controller.switchBranch(nil)
        let list = try #require(controller.dropdown?.list)
        #expect(await waitUntil { list.rows.count == 2 })
        #expect(list.rows.first(where: \.isCurrent)?.title == "main" && list.selected == nil)
        type(list, "oth")
        press(list, "\r", code: 36)
        #expect(controller.dropdown?.isVisible == false)
    }

    @Test func showsTheProjectAndFollowsTheBranch() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = opened(fixture)
        let items = controller.window?.toolbar?.items ?? []
        #expect(controller.projectButton.name == fixture.folder.lastPathComponent)
        #expect(items.contains { $0.view === controller.projectButton } && items.contains { $0.view === controller.branchButton })
        #expect(await waitUntil { controller.branchButton.name == "main" })
        fixture.git(["switch", "-q", "other"])
        #expect(await waitUntil { controller.branchButton.name == "other" })
    }

    @Test func noBranchButtonWithoutARepository() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.model.errorMessage != nil })
        #expect(toolbarHides(controller, controller.branchButton) == true)
        controller.switchBranch(nil)
        #expect(controller.dropdown == nil)
    }

    @Test func choosingABranchSwitchesToIt() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = opened(fixture)
        try await chooseOther(controller)
        #expect(await waitUntil { controller.branchButton.name == "other" && controller.branchButton.isEnabled })
        #expect(controller.window?.attachedSheet == nil)
    }

    @Test func gitsRefusalIsShownAndNothingIsLost() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = opened(fixture)
        fixture.git(["switch", "-q", "other"])
        fixture.write("a.txt", "theirs\n")
        fixture.git(["commit", "-q", "-a", "-m", "third"])
        fixture.git(["switch", "-q", "main"])
        fixture.write("a.txt", "unsaved\n")
        try await chooseOther(controller)
        #expect(await waitUntil { controller.window?.attachedSheet != nil })
        #expect(controller.model.head == .branch("main"))
        #expect(try String(contentsOf: fixture.folder.appendingPathComponent("a.txt"), encoding: .utf8) == "unsaved\n")
    }

    @Test func asksWhileACommandRuns() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = opened(fixture, command: "/bin/sleep 30")
        #expect(await waitUntil { controller.hasRunningCommand })
        try await chooseOther(controller)
        let sheet = try #require(controller.window?.attachedSheet)
        await pump(0.5)
        #expect(controller.model.head == .branch("main"))
        controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { controller.branchButton.name == "other" })
    }

    @Test func projectsOpenThroughTheApplication() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let recent = RecentProjects(storage: MemoryStorage())
        let another = try TemporaryFolder()
        recent.note(URL(fileURLWithPath: "/no-such-folder/gone"))
        recent.note(another.url)
        recent.note(fixture.folder)
        controller.recent = recent
        var opened: [String] = [], folders = 0
        controller.onOpenProject = { opened.append($0.path) }
        controller.onOpenFolder = { folders += 1 }

        controller.switchProject(nil)
        var panel = try #require(controller.dropdown)
        #expect(panel.parent === controller.window && panel.firstResponder === panel.list)
        #expect(panel.list.rows.map(\.isCurrent) == [true, false, false])
        #expect(panel.list.rows.allSatisfy { $0.detail.isEmpty && !$0.toolTip.isEmpty })
        #expect(await waitUntil { panel.list.rows.last?.isMissing == true })
        press(panel.list, "\r", code: 36)
        #expect(opened == [RecentProjects.path(another.url)] && !panel.isVisible && panel.parent == nil)

        // Once more on the same button closes it; the current project only closes the list.
        controller.switchProject(nil)
        panel = try #require(controller.dropdown)
        controller.switchProject(nil)
        #expect(!panel.isVisible)
        #expect(opened.count == 1 && folders == 0)
    }

    @Test func onlyProjectsOfTheSameNameShowWhereTheyAre() {
        let recent = RecentProjects(storage: MemoryStorage())
        for path in ["/no-such-folder/shop", "/no-such-folder/old/shop", "/no-such-folder/bakery"] { recent.note(URL(fileURLWithPath: path)) }
        let list = FilterListView(twoLines: false, label: "Test")
        RecentList.connect(list, to: recent) { nil }
        #expect(list.rows.map(\.detail) == ["", "/no-such-folder/old/shop", "/no-such-folder/shop"])
    }

    @Test func closingTheWindowClosesTheDropdown() {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        controller.recent = RecentProjects(storage: MemoryStorage())
        controller.switchProject(nil)
        let panel = controller.dropdown
        controller.window?.close()
        #expect(panel?.isVisible == false)
    }

    @Test func aProjectHasALetterAndAColorOfItsOwn() {
        #expect(["shop", "web-shop", "my web shop", "2048", "---"].map(ProjectBadge.letters) == ["S", "WS", "MW", "2", ""])
        #expect(ProjectBadge.color("shop") == ProjectBadge.color("shop") && Set((0..<40).map { ProjectBadge.color("project \($0)") }).count > 4)
        let button = HeaderButton(icon: .symbol("arrow.triangle.branch"), label: "Branch")
        button.show("main")
        let width = button.intrinsicContentSize.width
        button.show("feature/cart")
        #expect(button.intrinsicContentSize.width > width && button.title == "feature/cart")
    }

    @Test func aLongBranchIsNamedInFullAsSoonAsTheWindowOpens() async {
        let fixture = WindowFixture(), branch = "feature/checkout/show-the-price-of-every-item-in-the-cart"
        defer { fixture.tearDown() }
        fixture.makeRepo(changing: ["a.txt": []])
        fixture.git(["switch", "-q", "-c", branch])
        let controller = fixture.open(command: nil)
        #expect(await waitUntil { controller.model.head == .branch(branch) })
        #expect(await waitUntil { controller.branchButton.title == branch })
    }

    @Test func symbolsShowThatThePointerIsThere() {
        let button = IconButton("xmark", "Close"), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        button.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(button)
        window.contentView?.layoutSubtreeIfNeeded()
        func drawn() -> Data? {
            let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
            button.cacheDisplay(in: button.bounds, to: rep)
            return rep.tiffRepresentation
        }
        let plain = drawn()
        button.mouseEntered(with: NSEvent())
        #expect(drawn() != plain)
        button.mouseExited(with: NSEvent())
        #expect(drawn() == plain)
    }

    @Test func anOpenDropdownMarksItsButton() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = opened(fixture)
        #expect(await waitUntil { controller.model.head != nil })
        controller.switchBranch(nil)
        #expect(controller.branchButton.isOpen && !controller.projectButton.isOpen)
        controller.dropdown?.close()
        #expect(!controller.branchButton.isOpen)
    }

    @Test func aBranchIsNamedInFull() async {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = opened(fixture), long = "feature/" + String(repeating: "long-", count: 14)
        #expect(await waitUntil { controller.model.head != nil })
        controller.window?.setContentSize(NSSize(width: 1300, height: 500))
        controller.projectButton.show(String(repeating: "long-project-", count: 8))
        controller.branchButton.show(long)
        controller.window?.layoutIfNeeded()
        #expect(controller.branchButton.title == long && controller.branchButton.frame.width > 220 && controller.projectButton.frame.width <= 220)
        // Only where it would push the other buttons out.
        controller.window?.setContentSize(NSSize(width: 900, height: 500))
        controller.window?.layoutIfNeeded()
        #expect(controller.branchButton.title.hasPrefix("feature/") && controller.branchButton.title.contains("\u{2026}"))
        #expect(controller.branchButton.window != nil && controller.projectButton.window != nil)
    }

    @Test func thePointerCountsAlsoWithATooltip() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        let quiet = IconButton("xmark", "Close"), strip = IconStrip()
        for view in [quiet, strip] as [NSView] { window.contentView?.addSubview(view) }
        for button in [quiet, strip.scriptsButton, strip.gitButton] + strip.buttons.values {
            // Its tooltip has a tracking area before ours is asked for.
            _ = button.addToolTip(button.bounds, owner: "Close" as NSString, userData: nil)
            button.updateTrackingAreas()
            button.updateTrackingAreas()
            let own = button.trackingAreas.filter { $0 is PointerArea }
            #expect(button.toolTip != nil && own.count == 1 && own[0].owner === button && own[0].options.contains(.mouseEnteredAndExited))
        }
    }

    @Test func projectsAreInGroups() throws {
        let recent = RecentProjects(storage: MemoryStorage()), list = FilterListView(twoLines: false, label: "Test")
        for name in ["bakery", "shop", "tea", "coffee"] { recent.note(URL(fileURLWithPath: "/no-such-folder/" + name)) }
        recent.setGroup("Work", of: "/no-such-folder/shop")
        recent.setGroup("Work", of: "/no-such-folder/bakery")
        recent.setGroup("Home", of: "/no-such-folder/tea")
        RecentList.connect(list, to: recent) { nil }
        func names() -> [String] { list.shown.map { String(repeating: " ", count: $0.depth) + $0.title } }
        #expect(names() == ["Home", " tea", "Work", " shop", " bakery", "coffee"])
        func choose(_ title: String, _ row: String) throws {
            let row = try #require(list.shown.first { $0.title == row })
            try #require(list.contextMenu?(row).first { $0.title == title }).choose(nil)
        }
        // A group is found by its name, also a closed one.
        list.onToggle(list.shown[2])
        #expect(names() == ["Home", " tea", "Work", "coffee"] && recent.closedGroups == ["Work"])
        type(list, "work")
        #expect(names() == ["shop", "bakery"])
        list.clearFilter()
        list.onToggle(try #require(list.shown.first { $0.title == "Work" }))
        try choose("Move to \u{201C}Home\u{201D}", "shop")
        #expect(names() == ["Home", " tea", " shop", "Work", " bakery", "coffee"])
        try choose("Take out of \u{201C}Home\u{201D}", "tea")
        try choose("Ungroup \u{201C}Work\u{201D}", "Work")
        #expect(names() == ["Home", " shop", "coffee", "tea", "bakery"])
        recent.renameGroup("Home", to: "House")
        // Opened again, a project keeps its group.
        recent.note(URL(fileURLWithPath: "/no-such-folder/shop"))
        #expect(recent.groups == ["/no-such-folder/shop": "House"])
        recent.setGroup(nil, of: "/no-such-folder/shop")
        RecentList.connect(list, to: recent) { nil }
        #expect(list.tree == nil && names() == ["shop", "coffee", "tea", "bakery"])
    }
}

@Suite(.serialized) @MainActor
struct OlderToolbarTests {
    @Test func itemsLeaveAndComeBackInTheirPlace() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        let toolbar = try #require(controller.window?.toolbar)
        let all = toolbar.items.map(\.itemIdentifier)
        if #available(macOS 15, *) { for item in toolbar.items { item.isHidden = false } }
        for identifier in [ProjectWindowController.nodeItem, ProjectWindowController.runItem, ProjectWindowController.branchItem] {
            controller.showToolbarItem(identifier, false, canHide: false)
        }
        #expect(toolbar.items.map(\.itemIdentifier) == all.filter { ![ProjectWindowController.nodeItem, ProjectWindowController.runItem, ProjectWindowController.branchItem].contains($0) })
        for identifier in [ProjectWindowController.runItem, ProjectWindowController.branchItem, ProjectWindowController.nodeItem] {
            controller.showToolbarItem(identifier, true, canHide: false)
        }
        #expect(toolbar.items.map(\.itemIdentifier) == all)
        #expect(toolbar.items.first { $0.itemIdentifier == ProjectWindowController.runItem }?.view === controller.runButton)
    }
}

/// Before macOS 15 a hidden item is not in the toolbar at all.
@MainActor
func toolbarHides(_ controller: ProjectWindowController, _ view: NSView) -> Bool? {
    let item = controller.window?.toolbar?.items.first { $0.view === view }
    if #available(macOS 15, *) { return item?.isHidden }
    return item == nil
}
