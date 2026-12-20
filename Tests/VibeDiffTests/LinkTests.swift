import AppKit
import Testing
@testable import VibeDiff
@testable import VibeDiffCore

@Suite(.serialized) @MainActor
struct LinkTests {
    private func point(_ view: CodeView, _ row: Int, _ column: Int, side: LineSide? = nil) -> NSPoint {
        let origin = view.columns.first { $0.side == side }!.textOrigin
        return NSPoint(x: origin + (CGFloat(column) + 0.5) * view.charWidth, y: view.top(ofRow: row) + view.lineHeight / 2)
    }

    private func click(_ view: CodeView, _ point: NSPoint, _ flags: NSEvent.ModifierFlags = .command) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: view.window!.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    private func shown(old: String, new: String, _ hunk: Hunk, mode: DiffMode) async -> CodeFixture {
        let fixture = CodeFixture()
        fixture.controller.mode = mode
        fixture.show(FileDiff(old: TextLines(old), new: TextLines(new), hunks: [hunk]), path: "a.ts")
        #expect(await waitUntil { fixture.controller.syntax.newTree != nil && fixture.codeView.rows.count > 0 })
        return fixture
    }

    @Test(arguments: DiffMode.allCases) func onlyTheWordUnderThePointerIsALink(mode: DiffMode) async throws {
        let fixture = await shown(old: "const card = 1;\n\tcard + gone;\n", new: "const card = 1;\n\tcard + card;\n", Hunk(old: 1..<2, new: 1..<2), mode: mode)
        let view = fixture.codeView, side: LineSide? = mode == .split ? .new : nil
        // The fixture's model shows no file, so the names come straight from the tree.
        view.linkSource = { fixture.controller.syntax.newTree?.link(line: $0, utf16Offset: $1) }
        let row = try #require(view.rows.lastIndex { $0.newLine == 1 })
        // Behind a tab, which is four columns wide.
        for column in [4, 7, 11, 14] { #expect(view.link(at: point(view, row, column, side: side))?.link.name == "card") }
        for column in [0, 3, 8, 9, 15, 16, 40] { #expect(view.link(at: point(view, row, column, side: side)) == nil) }
        #expect(view.link(at: NSPoint(x: 4, y: view.top(ofRow: row) + 5)) == nil && view.link(at: point(view, 40, 5, side: side)) == nil)
        if mode == .split {
            #expect(view.link(at: point(view, row, 5, side: .old)) == nil && view.link(at: point(view, 0, 7, side: .old))?.link.name == "card")
        }
        if mode == .unified { #expect(view.link(at: point(view, row - 1, 5)) == nil) }

        // Underlined only with Command alone.
        view.showLink(at: point(view, row, 5, side: side), [])
        #expect(view.hoveredLink == nil)
        view.showLink(at: point(view, row, 5, side: side), .command)
        #expect(view.hoveredLink?.link.range == 1..<5)
        view.showLink(at: point(view, row, 5, side: side), [.command, .shift])
        #expect(view.hoveredLink == nil)

        var opened: [String] = [], clicked = 0
        view.onOpenLink = { link, _ in opened.append(link.name) }
        view.onClickLine = { _ in clicked += 1 }
        click(view, point(view, row, 5, side: side))
        #expect(opened == ["card"] && clicked == 0 && !view.hasSelection)
        click(view, point(view, row, 9, side: side))
        click(view, point(view, row, 5, side: side), [])
        #expect(opened == ["card"] && clicked == 2)
    }

    private struct Project {
        let fixture = WindowFixture()
        let controller: ProjectWindowController
        @MainActor var view: CodeView { controller.code.codeView }

        init(_ files: [String: String], changed: [String: String] = [:]) async {
            fixture.git(["init", "-q", "-b", "main"])
            for (path, text) in files { fixture.write(path, text) }
            fixture.git(["add", "-A"])
            fixture.git(["commit", "-q", "-m", "start"])
            for (path, text) in changed { fixture.write(path, text) }
            controller = fixture.open(command: nil)
            let model = controller.model
            #expect(await waitUntil { model.hasList })
        }

        func isShown(_ path: String) async -> Bool {
            await waitUntil { controller.model.selection?.path == path && !controller.code.isPreparing && controller.code.headerPath == path && !view.rows.isEmpty && controller.code.syntax.newTree != nil }
        }
    }

    private let lines = (0..<300).map { "// line \($0)\n" }.joined()

    @Test func aComponentOpensItsFileAndBackReturns() async throws {
        let app = "import { Button } from '@/ui';\nimport './theme.ts';\n\(lines)const page = <Button />;\n"
        let project = await Project([
            "src/app.tsx": app + "// old\n", "src/ui/index.ts": "export * from './Button';\n", "src/ui/Button.tsx": lines + "export const Button = () => null;\n",
            "src/theme.ts": "export const dark = 1;\n", "tsconfig.json": "{ \"compilerOptions\": { \"paths\": { \"@/*\": [\"./src/*\"] } } }",
        ], changed: ["src/app.tsx": app + "// new\n"])
        defer { project.fixture.tearDown() }
        let controller = project.controller, view = project.view
        #expect(await project.isShown("src/app.tsx"))
        #expect(controller.code.mode == .unified && !controller.trail.canGoBack)
        let row = try #require(view.rows.firstIndex { $0.newLine == 302 })
        #expect(view.isInView(row))
        let top = view.visibleRect.minY
        click(view, point(view, row, 16))
        #expect(await project.isShown("src/ui/Button.tsx"))
        #expect(await waitUntil { view.markedLine?.line == 300 })
        #expect(view.isInView(300) && controller.fileTabs.tabs.count == 2)

        controller.goBack(nil)
        #expect(await project.isShown("src/app.tsx"))
        #expect(await waitUntil { view.markedLine?.line == 302 })
        // As it was left: the changes, not the whole file.
        #expect(controller.code.mode == .unified && view.visibleRect.minY == top && controller.trail.canGoForward && !controller.trail.canGoBack)
        controller.goForward(nil)
        #expect(await project.isShown("src/ui/Button.tsx"))
        #expect(await waitUntil { view.markedLine?.line == 300 })

        // The path of an import opens the file, at its top.
        controller.openFile("src/app.tsx", line: 1)
        #expect(await project.isShown("src/app.tsx"))
        #expect(await waitUntil { view.markedLine?.line == 0 })
        click(view, point(view, 1, 12))
        #expect(await project.isShown("src/theme.ts"))
        #expect(view.markedLine == nil)
    }

    @Test func anEnvironmentVariableLeadsToItsFile() async throws {
        let project = await Project([".gitignore": ".env*\n", "src/a.ts": "const url = process.env.API_URL;\nconst none = process.env.NONE;\n", "README.md": "\n"])
        defer { project.fixture.tearDown() }
        project.fixture.write(".env", "# for now\nAPI_KEY=1\nAPI_URL=https://example.com\n")
        let controller = project.controller, view = project.view
        controller.openFile("src/a.ts", line: nil)
        #expect(await project.isShown("src/a.ts"))
        // Nothing sets it, so nothing is said either.
        click(view, point(view, 1, 28))
        await pump(0.5)
        #expect(controller.linkHint == nil && controller.dropdown == nil && controller.model.selection?.path == "src/a.ts")
        click(view, point(view, 0, 26))
        #expect(await waitUntil { controller.model.selection?.path == ".env" && view.markedLine?.line == 2 })
        controller.goBack(nil)
        #expect(await waitUntil { controller.model.selection?.path == "src/a.ts" })
    }

    @Test func theCursorIsTheCodesOnlyOverTheCode() async throws {
        let project = await Project(["a.ts": "let a = 1;\n"])
        defer { project.fixture.tearDown() }
        let controller = project.controller, view = project.view
        controller.openFile("a.ts", line: nil)
        #expect(await project.isShown("a.ts"))
        func move(to point: NSPoint) {
            view.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        let middle = NSPoint(x: view.visibleRect.midX, y: view.visibleRect.midY)
        move(to: middle)
        #expect(view.isPointerInside && NSCursor.current == .iBeam)
        // A panel lies over it.
        controller.showSearchPanel(nil)
        move(to: middle)
        #expect(!view.isPointerInside && NSCursor.current == .arrow)
        controller.searchPanel.close(restoringFocus: true)
        move(to: middle)
        #expect(view.isPointerInside)
        view.mouseExited(with: NSEvent())
        #expect(!view.isPointerInside && NSCursor.current == .arrow)
    }

    @Test func inTheSameFileTheModeStays() async throws {
        let start = "function total() {}\n", end = "total();\n"
        let project = await Project(["a.ts": start + lines + end + "// old\n"], changed: ["a.ts": start + lines + end + "// new\n"])
        defer { project.fixture.tearDown() }
        let controller = project.controller, view = project.view
        #expect(await project.isShown("a.ts"))
        #expect(view.row(showing: .init(side: .new, line: 0), in: nil) == nil)
        click(view, point(view, try #require(view.rows.firstIndex { $0.newLine == 301 }), 2))
        #expect(await waitUntil { view.markedLine?.line == 0 })
        #expect(controller.code.mode == .unified && view.row(showing: .init(side: .new, line: 0), in: nil).map(view.isInView) == true)
        // On the definition itself: who uses it.
        #expect(await waitUntil { controller.code.usageCounter.usages(atLine: 0) != nil })
        click(view, point(view, try #require(view.row(showing: .init(side: .new, line: 0), in: nil)), 10))
        #expect(controller.dropdown?.list.rows.map(\.title) == ["total();"])
        controller.dropdown?.close()
        controller.goBack(nil)
        #expect(await waitUntil { view.markedLine?.line == 301 })
    }

    @Test func whatIsOutsideTheProjectSaysSo() async throws {
        let project = await Project([".gitignore": "node_modules\n", "a.ts": "import { useState } from 'react';\nlist().pay();\nlist().never();\n",
                                     "b.ts": "class A {\n  pay() {}\n}\nclass B {\n  pay() {}\n}\n", "node_modules/react/index.js": ""])
        defer { project.fixture.tearDown() }
        let controller = project.controller, view = project.view
        controller.openFile("a.ts", line: nil)
        #expect(await project.isShown("a.ts"))
        func hint() -> String? { (controller.linkHint?.contentViewController?.view.subviews.first as? NSTextField)?.stringValue }
        click(view, point(view, 0, 12))
        #expect(await waitUntil { hint()?.contains("the package react") == true })
        click(view, point(view, 2, 9))
        #expect(await waitUntil { hint()?.contains("No definition of \u{201C}never\u{201D}") == true })
        #expect(!controller.trail.canGoBack)
        // Two classes have it, so there is a choice.
        click(view, point(view, 1, 8))
        #expect(await waitUntil { controller.dropdown?.list.rows.count == 2 })
        controller.dropdown?.list.onChoose(controller.dropdown!.list.rows[1])
        #expect(await project.isShown("b.ts"))
        #expect(await waitUntil { view.markedLine?.line == 4 })
        #expect(controller.trail.canGoBack)
    }
}
