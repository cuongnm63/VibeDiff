import AppKit
import Testing
import VibeDiffTestSupport
@testable import VibeDiff
@testable import VibeDiffCore

/// Scripts run through an invented `npm`, a shell script on a PATH of its own.
@Suite(.serialized) @MainActor
struct ScriptTests {
    private let tools: TemporaryFolder

    init() throws { tools = try TemporaryFolder() }

    /// `npm run dev` waits for an end it may ignore; its child writes its process id.
    private func opened(_ fixture: WindowFixture, npm: String) throws -> ProjectWindowController {
        try tools.executable("npm", "#!/bin/sh\n" + npm)
        fixture.write("package.json", #"{"scripts": {"dev": "x", "test": "y"}}"#)
        fixture.write("web/package.json", #"{"name": "shop-web", "scripts": {"dev": "z"}}"#)
        fixture.makeRepo(changing: ["a.txt": [3]])
        let controller = fixture.open(command: nil)
        let path = tools.url.path + ":/usr/bin:/bin"
        controller.runner.environment = { ["PATH": path, "HOME": "/var/empty"] }
        return controller
    }

    private func row(_ controller: ProjectWindowController, _ index: Int) throws -> TreeRow {
        controller.showScriptList(nil)
        return try #require(controller.sidebar.scripts.list.rows.indices.contains(index) ? controller.sidebar.scripts.list.rows[index] : nil)
    }

    private func text(_ fixture: WindowFixture, _ name: String) -> String {
        (try? String(contentsOf: fixture.folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    private func hidden(_ controller: ProjectWindowController, _ view: NSView) -> Bool? {
        toolbarHides(controller, view)
    }

    private static let dev = ScriptID(folder: "", name: "dev")

    @Test func aClickRunsAScriptAndTheHeaderFollows() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: #"echo "hello $2"; echo "$@ in $(basename "$PWD")" >> log; [ "$2" = test ] && exit 3; exec sleep 60"#)
        #expect(await waitUntil { controller.model.packages.count == 2 })
        #expect(controller.strip.scriptsButton.isHidden == false && hidden(controller, controller.runButton) == true)
        let list = controller.sidebar.scripts.list
        _ = try row(controller, 0)
        #expect(list.rows.map(\.name) == [fixture.folder.lastPathComponent, "dev", "test", "shop-web", "dev"])

        list.onOpen(try row(controller, 1))
        let run = try #require(controller.runner.runs.first)
        #expect(await waitUntil { run.state == .running && !text(fixture, "log").isEmpty })
        #expect(controller.codeArea.isPanelShown && list.rows[1].isMarked && !list.rows[4].isMarked)
        #expect(controller.scriptButton.name == "dev" && hidden(controller, controller.runButton) == false && controller.stopButton.isEnabled)
        #expect(controller.runButton.toolTip?.hasPrefix("Restart") == true)
        #expect(await waitUntil { String(decoding: run.terminalView?.getBufferAsData() ?? Data(), as: UTF8.self).contains("hello dev") })
        for (name, isDark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false)] {
            controller.window?.appearance = NSAppearance(named: name)
            #expect(await waitUntil { ((run.terminalView?.nativeBackgroundColor.usingColorSpace(.sRGB)?.redComponent ?? 0.5) < 0.5) == isDark })
        }
        // Next to its output: again, and stop.
        #expect(run.runButton.symbol == "arrow.clockwise" && run.stopButton.isEnabled && run.runButton.frame.width == ActionButton.size)
        let before = run.pid
        click(run.runButton)
        #expect(await waitUntil { run.state == .running && run.pid != before })
        // Once more on the running one starts nothing.
        let pid = run.pid
        list.onOpen(try row(controller, 1))
        await pump(0.3)
        #expect(run.pid == pid && run.state == .running)

        list.onOpen(try row(controller, 2))
        let test = try #require(controller.runner.run(of: ScriptID(folder: "", name: "test")))
        #expect(await waitUntil { test.state == .ended(exitCode: 3) })
        #expect(test.status.contains("3") && controller.panel.tabs.count == 2 && controller.panel.shown === test)
        #expect(!controller.stopButton.isEnabled)
        #expect(!test.stopButton.isEnabled && test.runButton.symbol == "play.fill" && controller.runButton.symbol == "play.fill")
        list.onOpen(try row(controller, 4))
        #expect(await waitUntil { text(fixture, "web/log").hasPrefix("run dev in web") })
        #expect(controller.scriptButton.name == "dev \u{00B7} shop-web")
        #expect(controller.runner.history.map(\.name) == ["dev", "test", "dev"])

        // A click on the number is one on the icon, and they hide together.
        let strip = controller.strip, badge = strip.badge
        strip.layoutSubtreeIfNeeded()
        let middle = strip.convert(NSPoint(x: badge.bounds.midX, y: badge.bounds.midY), from: badge)
        #expect(strip.hitTest(strip.superview!.convert(middle, from: strip)) === strip.scriptsButton)
        strip.show(nil, hasScripts: false, showsScripts: false)
        #expect(badge.isHidden)
        strip.show(.changes, hasScripts: true, showsScripts: true)

        // Two run. Choosing one used before runs it again; one that runs is only shown.
        #expect(controller.scriptButton.badge == 2 && controller.strip.running == 2 && !controller.strip.badge.isHidden)
        controller.chooseScript(nil)
        let used = try #require(controller.dropdown?.list)
        #expect(used.rows.map(\.title) == ["dev \u{00B7} shop-web", "test", "dev"])
        used.onChoose(used.rows[2])
        #expect(controller.panel.shown === run && run.pid == pid && controller.scriptButton.name == "dev")
        used.onChoose(used.rows[1])
        #expect(test.state == .starting && controller.panel.shown === test)
        #expect(await waitUntil { test.state == .ended(exitCode: 3) })
        controller.runner.stop(Self.dev)
        #expect(await waitUntil { controller.strip.running == 1 })
    }

    /// `other` has another package; in the top folder something was installed before.
    private func openedWithOther(_ fixture: WindowFixture, npm: String) async throws -> ProjectWindowController {
        let controller = try opened(fixture, npm: npm)
        controller.model.settleTime = .milliseconds(100)
        fixture.git(["checkout", "-q", "--", "."])
        fixture.git(["switch", "-q", "-c", "other"])
        fixture.write("package.json", #"{"scripts": {"dev": "x"}, "dependencies": {"left": "1"}}"#)
        fixture.git(["commit", "-q", "-a", "-m", "left"])
        fixture.git(["switch", "-q", "main"])
        fixture.write("node_modules/.keep", "")
        #expect(await waitUntil { controller.model.isWatching && controller.model.head == .branch("main") && controller.model.packages.count == 2 })
        await pump(0.5)
        return controller
    }

    private static let install = ScriptID(installIn: "")

    private func answer(_ controller: ProjectWindowController, _ response: NSApplication.ModalResponse) async throws {
        #expect(await waitUntil { controller.window?.attachedSheet != nil })
        let window = try #require(controller.window)
        window.endSheet(try #require(window.attachedSheet), returnCode: response)
        #expect(await waitUntil { window.attachedSheet == nil })
    }

    @Test func anotherBranchWithOtherPackagesAsksToInstallThem() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try await openedWithOther(fixture, npm: #"echo "$@" >> log; sleep 1"#)
        #expect(!controller.codeArea.isPanelShown && controller.runner.runs.isEmpty)
        fixture.git(["switch", "-q", "other"])
        #expect(await waitUntil { controller.installQuestion != nil })
        #expect(controller.installQuestion?.messageText == "Install the packages of \u{201C}other\u{201D}?" && controller.installQuestion?.informativeText.hasSuffix("npm install") == true)
        #expect(controller.runner.runs.isEmpty)
        // Back on the first branch there is nothing to ask.
        fixture.git(["switch", "-q", "main"])
        #expect(await waitUntil { controller.installQuestion == nil && controller.window?.attachedSheet == nil })
        fixture.git(["switch", "-q", "other"])
        try await answer(controller, .alertFirstButtonReturn)
        #expect(await waitUntil { controller.runner.run(of: Self.install)?.state == .running })
        // It is on screen, but is no script that Run would run again.
        #expect(controller.codeArea.isPanelShown && controller.panel.shown === controller.runner.run(of: Self.install))
        #expect(controller.runner.chosen == nil && controller.runner.history.isEmpty)
        #expect(await waitUntil { controller.branchButton.name == "Packages installed" })
        #expect(text(fixture, "log") == "install\n")
        // It goes away, and the panel with it.
        #expect(await waitUntil { controller.runner.runs.isEmpty && !controller.codeArea.isPanelShown })

        fixture.git(["switch", "-q", "main"])
        try await answer(controller, .alertSecondButtonReturn)
        controller.toggleInstallQuestion(nil)
        fixture.git(["switch", "-q", "other"])
        #expect(await waitUntil { controller.model.head == .branch("other") })
        await pump(0.8)
        #expect(controller.installQuestion == nil && controller.runner.runs.isEmpty && text(fixture, "log") == "install\n")
    }

    @Test func anInstallThatFailedStays() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try await openedWithOther(fixture, npm: "echo no such package; exit 1")
        fixture.git(["switch", "-q", "other"])
        try await answer(controller, .alertFirstButtonReturn)
        #expect(await waitUntil { controller.runner.run(of: Self.install)?.state == .ended(exitCode: 1) })
        await pump(2.5)
        #expect(controller.codeArea.isPanelShown && controller.panel.shown === controller.runner.run(of: Self.install))
    }

    @Test func scriptsRunWithTheChosenNode() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: "node >> log")
        for version in ["v18.20.4", "v22.3.0"] {
            let folder = tools.url.appendingPathComponent(".nvm/versions/node/\(version)/bin")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "#!/bin/sh\necho \(version)\n".write(to: folder.appendingPathComponent("node"), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path + "/node")
        }
        try tools.executable("node", "#!/bin/sh\necho shell\n")
        let environment = ["PATH": tools.url.path + ":/usr/bin:/bin", "HOME": tools.url.path]
        controller.runner.environment = { environment }
        #expect(await waitUntil { controller.model.packages.count == 2 && hidden(controller, controller.nodeButton) == false })
        func runs(_ expected: String) async -> Bool {
            controller.runner.run(Self.dev)
            return await waitUntil { text(fixture, "log").split(separator: "\n").last.map(String.init) == expected && controller.runner.runs[0].state == .ended(exitCode: 0) }
        }
        #expect(await runs("shell"))

        func choose(_ title: String) async throws {
            controller.chooseNode(nil)
            let list = try #require(controller.dropdown?.list)
            #expect(await waitUntil { list.rows.contains { $0.title == title } })
            list.onChoose(try #require(list.rows.first { $0.title == title }))
        }
        try await choose("v18.20.4")
        #expect(await waitUntil { controller.nodeButton.name == "18.20.4" })
        #expect(await runs("v18.20.4"))
        // Another branch asks for another one by itself, and the first one keeps its own.
        fixture.git(["checkout", "-q", "-b", "next"])
        fixture.write(".nvmrc", "22\n")
        #expect(await waitUntil { controller.nodeButton.name == "22.3.0" })
        #expect(await runs("v22.3.0"))
        fixture.git(["checkout", "-q", "main"])
        #expect(await waitUntil { controller.nodeButton.name == "18.20.4" })
        try await choose("From .nvmrc")
        #expect(await waitUntil { controller.nodeButton.name == "22.3.0" })
        fixture.write(".nvmrc", "20\n")
        #expect(await waitUntil { controller.nodeButton.name == "20 missing" })
        controller.runner.run(Self.dev)
        #expect(await waitUntil { if case .failed(let reason) = controller.runner.runs[0].state { reason.contains("20") && reason.contains(".nvmrc") } else { false } })
    }

    @Test func shellScriptsRunLikeTheOthers() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        // It is not executable, and its name is nothing that a shell should read.
        let path = "scripts/set up; touch bad.sh"
        fixture.write(path, "#!/usr/bin/env bash\necho \"$0 in $(basename \"$PWD\") with $SHOP\" >> log\nexec sleep 60\n")
        fixture.makeRepo(changing: ["a.txt": [3]])
        let controller = fixture.open(command: nil)
        controller.runner.environment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "SHOP": "coffee"] }
        // A project without a package.json has the list too, but nothing to choose a Node.js for.
        #expect(await waitUntil { controller.model.shellScripts == [path] })
        #expect(!controller.strip.scriptsButton.isHidden && hidden(controller, controller.nodeButton) == true)
        let list = controller.sidebar.scripts.list
        _ = try row(controller, 0)
        #expect(list.rows.map(\.name) == ["Shell Scripts", path])
        list.onOpen(list.rows[1])
        let run = try #require(controller.runner.runs.first), id = ScriptID(file: path)
        #expect(await waitUntil { run.state == .running && text(fixture, "log").hasSuffix("/\(path) in \(fixture.folder.lastPathComponent) with coffee\n") })
        #expect(run.status == path && controller.scriptButton.name == path && list.rows[1].isMarked && controller.runner.history == [id] && controller.project.chosenScript == id)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("bad.sh").path))
        // A click only shows one that runs; Run starts it again.
        let pid = run.pid
        list.onOpen(list.rows[1])
        #expect(run.pid == pid)
        controller.runScript(nil)
        #expect(await waitUntil { run.state == .running && run.pid != pid })
        controller.runner.stop(id)
        #expect(await waitUntil { !run.isActive })

        func menu(_ path: String) -> [String] { controller.fileMenu(for: [TreeRow(id: path, name: path)])?.items.map(\.title) ?? [] }
        #expect(menu(path).first == "Run" && menu("a.txt").first == "Open")
        controller.runner.run(ScriptID(file: "gone.sh"))
        #expect(await waitUntil { controller.runner.runs.last?.status == "There is no gone.sh now." })
    }

    @Test func stopEndsEvenWhatIgnoresIt() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: "trap '' INT TERM HUP\n(trap '' INT TERM HUP; while :; do sleep 1; done) &\necho $! > child\nwhile :; do sleep 1; done")
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.run(Self.dev)
        let run = controller.runner.runs[0]
        #expect(await waitUntil { !text(fixture, "child").isEmpty })
        let group = run.pid
        #expect(liveProcesses(group: group) >= 2)
        controller.stopScript(nil)
        #expect(run.state == .stopping)
        #expect(await waitUntil { run.state == .ended(exitCode: nil) })
        #expect(liveProcesses(group: group) == 0)
    }

    @Test func restartWaitsForTheOldOne() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        // Holds a lock as a server holds its port, and needs half a second to give it back.
        let controller = try opened(fixture, npm: """
        if ! mkdir lock 2>/dev/null; then echo busy >> log; exit 9; fi
        trap 'sleep 0.5; rmdir lock; exit 0' INT
        echo up >> log
        while :; do sleep 0.1; done
        """)
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.run(Self.dev)
        let run = controller.runner.runs[0]
        #expect(await waitUntil { text(fixture, "log") == "up\n" })
        let pid = run.pid
        controller.runScript(nil)
        #expect(await waitUntil { text(fixture, "log") == "up\nup\n" && run.state == .running })
        #expect(run.pid != pid && controller.runner.runs.count == 1 && liveProcesses(group: pid) == 0)
    }

    /// Says yes when the script still runs, which is asked first.
    private func closeTab(_ index: Int, _ controller: ProjectWindowController) async {
        let count = controller.panel.tabs.count
        let isActive = (controller.panel.tabs[index] as? ScriptRun)?.isActive == true
        click(controller.panel.bar.tabs[index].closeButton)
        #expect((controller.window?.attachedSheet != nil) == isActive)
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        #expect(await waitUntil { controller.panel.tabs.count == count - 1 && controller.window?.attachedSheet == nil })
    }

    @Test func closingTheTabOrTheWindowEndsTheScript() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: "echo up >> log; sleep 60")
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.run(Self.dev)
        #expect(await waitUntil { text(fixture, "log") == "up\n" })
        var group = controller.runner.runs[0].pid
        await closeTab(0, controller)
        #expect(controller.runner.runs.isEmpty && !controller.codeArea.isPanelShown)
        #expect(await waitUntil { liveProcesses(group: group) == 0 })

        controller.runner.run(Self.dev)
        #expect(await waitUntil { text(fixture, "log") == "up\nup\n" })
        group = controller.runner.runs[0].pid
        #expect(controller.windowShouldClose(controller.window!) == false && controller.window?.attachedSheet != nil)
        controller.window?.endSheet(controller.window!.attachedSheet!, returnCode: .alertFirstButtonReturn)
        #expect(await waitUntil { liveProcesses(group: group) == 0 })
    }

    /// SIGINT takes a second to handle, as a server that closes its connections.
    private static let slowToEnd = "trap 'sleep 1; echo clean >> log; rmdir lock; exit 0' INT\nmkdir lock || { echo busy >> log; exit 9; }\necho up >> log\nwhile :; do sleep 0.1; done"

    @Test(arguments: [false, true])
    func closingLeavesAScriptTimeToCleanUp(window closesWindow: Bool) async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: Self.slowToEnd)
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.run(Self.dev)
        #expect(await waitUntil { text(fixture, "log") == "up\n" })
        let group = controller.runner.runs[0].pid
        if closesWindow { controller.window?.close() } else { await closeTab(0, controller) }
        #expect(await waitUntil { text(fixture, "log") == "up\nclean\n" })
        #expect(await waitUntil { liveProcesses(group: group) == 0 })
    }

    @Test func aNewRunWaitsForTheClosedOne() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: Self.slowToEnd)
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.run(Self.dev)
        #expect(await waitUntil { text(fixture, "log") == "up\n" })
        await closeTab(0, controller)
        // Closed while it waits for the first one: the next waits for that too.
        controller.runner.run(Self.dev)
        await closeTab(0, controller)
        controller.runner.run(Self.dev)
        #expect(await waitUntil { text(fixture, "log") == "up\nclean\nup\n" })
    }

    @Test func runRightAfterOpeningWaitsForThePackages() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        try tools.executable("pnpm", "#!/bin/sh\necho \"pnpm $@ in $(basename \"$PWD\")\" >> \"$HOME/log\"\n")
        fixture.write("package.json", #"{"packageManager": "pnpm@9.0.0", "scripts": {"dev": "x"}}"#)
        fixture.write("web/package.json", #"{"scripts": {"dev": "z"}}"#)
        fixture.makeRepo(changing: ["inner/a.txt": [3]])
        // A subfolder is opened: the packages still belong to the whole repository.
        let controller = fixture.open(command: nil, subfolder: "inner")
        let path = tools.url.path + ":/usr/bin:/bin", home = tools.url.path
        controller.runner.environment = { ["PATH": path, "HOME": home] }
        #expect(!controller.model.hasReadPackages)
        controller.runner.run(ScriptID(folder: "web", name: "dev"))
        #expect(await waitUntil { (try? String(contentsOf: self.tools.url.appendingPathComponent("log"), encoding: .utf8)) == "pnpm run dev in web\n" })

        controller.runner.run(ScriptID(folder: "gone", name: "dev"))
        #expect(await waitUntil { controller.runner.runs[1].status.contains("no package.json with scripts in gone") })
    }

    @Test func theKeyboardStaysInThePanelOrGoesToTheCode() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: "echo up >> log; exec sleep 60")
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.run(Self.dev)
        #expect(await waitUntil { text(fixture, "log") == "up\n" })
        // A script that starts while a terminal has the keyboard takes it over, also one that cannot start.
        controller.showTerminal(nil)
        #expect(controller.terminal.hasFocus)
        controller.runner.run(ScriptID(folder: "gone", name: "dev"))
        #expect(controller.panel.hasFocus && !controller.terminal.hasFocus)
        #expect(await waitUntil { controller.runner.run(of: ScriptID(folder: "gone", name: "dev"))?.isActive == false })
        #expect(controller.panel.hasFocus)
        await closeTab(2, controller)
        await closeTab(1, controller)
        #expect(controller.panel.shown is ScriptRun && controller.panel.hasFocus)
        controller.runScript(nil)
        #expect(await waitUntil { text(fixture, "log") == "up\nup\n" })
        #expect(controller.panel.hasFocus)
        await closeTab(0, controller)
        #expect(controller.window?.firstResponder === controller.code.codeView)
    }

    @Test func aMissingManagerIsSaidAndTheHistoryIsKept() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = try opened(fixture, npm: "exit 0")
        #expect(await waitUntil { !controller.model.packages.isEmpty })
        controller.runner.environment = { ["PATH": "/var/empty"] }
        controller.runner.run(Self.dev)
        #expect(await waitUntil { controller.runner.runs[0].status.contains("npm was not found") })
        #expect(!controller.runner.isRunning)

        let next = fixture.open(command: nil)
        #expect(next.scriptButton.name == "dev" && hidden(next, next.runButton) == false && next.runner.runs.isEmpty)
        next.chooseScript(nil)
        let list = try #require(next.dropdown?.list)
        #expect(list.rows.map(\.title) == ["dev"])
        list.onRemove?(list.rows[0])
        #expect(next.runner.history.isEmpty && hidden(next, next.runButton) == true)
    }
}
