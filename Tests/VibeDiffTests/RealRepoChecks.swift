import AppKit
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

/// Manual checks against a real repository; they run only when VIBEDIFF_CHECK_REPO names one. Not part of the normal run.
@Suite(.serialized) @MainActor
struct RealRepoChecks {
    nonisolated static let repo = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_REPO"]
    nonisolated static let out = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_OUT"] ?? NSTemporaryDirectory()

    private func git(_ arguments: [String], in directory: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func gitRows(_ output: String) -> [String] {
        var rows: [String] = []
        var inHunk = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") { inHunk = true; continue }
            guard inHunk, let sign = line.first, " +-".contains(sign) else { continue }
            var text = String(line.dropFirst())
            if text.hasSuffix("\r") { text.removeLast() }
            rows.append(String(sign) + text)
        }
        return rows
    }

    private func ourRows(_ diff: FileDiff) -> [String] {
        diff.unifiedRows(expanded: []).compactMap { row in
            guard let line = diff.line(of: row) else { return nil }
            switch row {
            case .added: return "+" + line
            case .removed: return "-" + line
            default: return " " + line
            }
        }
    }

    @Test(.enabled(if: repo != nil)) func compareRowsWithGitDiff() async throws {
        let folder = try #require(Self.repo)
        let client = try await GitClient.open(URL(fileURLWithPath: folder))
        let base = try await client.headRevision()
        var report = ""
        for file in try await client.changedFiles(since: base) {
            let loaded = try await client.load(file, since: base)
            switch loaded {
            case .message(let text):
                report += "\(file.path): message \"\(text)\"\n"
            case .diff(let diff):
                let rows = diff.unifiedRows(expanded: [])
                let added = diff.hunks.reduce(0) { $0 + $1.new.count }
                let removed = diff.hunks.reduce(0) { $0 + $1.old.count }
                let paths = [file.oldPath, file.path].compactMap { $0 }
                let expected = gitRows(git(["diff", "-U3", "-M", "--no-color", "--no-ext-diff", "--no-textconv", "HEAD", "--"] + paths, in: folder))
                let numstat = git(["diff", "--numstat", "-M", "HEAD", "--"] + paths, in: folder).split(separator: "\t").prefix(2).joined(separator: "/")
                let verdict = file.status == .added ? "untracked (no git diff)" : (expected == ourRows(diff) ? "MATCHES git diff" : "DIFFERS from git diff (\(expected.count) vs \(ourRows(diff).count))")
                report += "\(file.path): \(file.status) rows=\(rows.count) +\(added) -\(removed) numstat=\(numstat) \(verdict)\n"
            }
        }
        try report.write(toFile: Self.out + "/rows-report.txt", atomically: true, encoding: .utf8)
        print(report)
    }

    private func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    private func footprint() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
        process.arguments = ["-p", String(getpid())]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.contains("Footprint") || $0.contains("phys_footprint") }.joined(separator: "\n")
    }

    @Test(.enabled(if: repo != nil)) func drawTimeAndMemoryOnTenThousandLines() async throws {
        let folder = try #require(Self.repo)
        NSApplication.shared.setActivationPolicy(.accessory)
        let controller = ProjectWindowController(folder: URL(fileURLWithPath: folder), startupCommand: nil, chat: WindowFixture.noClaude, storage: MemoryStorage())
        controller.window?.alphaValue = 0.01
        controller.showWindow(nil)
        let path = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_FILE"] ?? "src/ten.swift"
        let file = ChangedFile(path: path, status: .modified)
        controller.model.selection = file
        #expect(await waitUntil { if case .diff = controller.model.loaded { true } else { false } })
        let view = controller.code.codeView
        // The rows appear when the colors are ready, or after the wait limit; a language without colors has none to wait for.
        #expect(await waitUntil { !view.rows.isEmpty && (Language(path: path) == nil || view.colorSource?(.new, 0..<1).first?.isEmpty == false) })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        /// Wall time of rendering the given area, in ms; includes the bitmap setup, so it is an upper bound of the draw.
        func time(_ rect: NSRect) -> Double {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return 0 }
            let start = ContinuousClock.now
            view.cacheDisplay(in: rect, to: rep)
            return Double((ContinuousClock.now - start).components.attoseconds) / 1e15
        }
        /// Time of `draw` alone, in ms, into a bitmap with the pixels of a Retina display.
        func drawTime() -> Double {
            let visible = view.visibleRect
            let context = CGContext(data: nil, width: Int(visible.width) * 2, height: Int(visible.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.translateBy(x: 0, y: visible.height * 2)
            context.scaleBy(x: 2, y: -2)
            context.translateBy(x: -visible.minX, y: -visible.minY)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let start = ContinuousClock.now
            view.draw(visible)
            return Double((ContinuousClock.now - start).components.attoseconds) / 1e15
        }
        var report = ""
        for mode in DiffMode.allCases {
            let start = ContinuousClock.now
            controller.code.mode = mode
            report += "switch to \(mode.rawValue): \(Double((ContinuousClock.now - start).components.attoseconds) / 1e15) ms\n"
            let total = view.rows.count
            var cold: [Double] = []
            var generator = SystemRandomNumberGenerator()
            for _ in 0..<100 {
                view.scrollToRow(Int.random(in: 0..<max(1, total - 60), using: &generator))
                cold.append(time(view.visibleRect))
            }
            var coldDraw: [Double] = []
            for _ in 0..<100 {
                view.scrollToRow(Int.random(in: 0..<max(1, total - 60), using: &generator))
                coldDraw.append(autoreleasepool { drawTime() })
            }
            var scrolling: [Double] = []
            let step = 3
            for row in stride(from: 0, to: total, by: step) {
                view.scrollToRow(row)
                scrolling.append(time(view.visibleRect))
            }
            var scrollingDraw: [Double] = []
            for row in stride(from: 0, to: total, by: step) {
                view.scrollToRow(row)
                scrollingDraw.append(autoreleasepool { drawTime() })
            }
            var strips: [Double] = []
            for index in 0..<200 {
                view.scrollToRow(1000 + index)
                strips.append(time(NSRect(x: view.visibleRect.minX, y: view.visibleRect.maxY - Theme.lineHeight, width: view.visibleRect.width, height: Theme.lineHeight)))
            }
            report += """
            mode=\(mode.rawValue) rows=\(total) viewport=\(Int(view.visibleRect.width))x\(Int(view.visibleRect.height))
            cold full viewport (n=\(cold.count)): median \(percentile(cold, 0.5)) ms, p95 \(percentile(cold, 0.95)) ms, max \(cold.max() ?? 0) ms
            cold full viewport, `draw` alone (n=\(coldDraw.count)): median \(percentile(coldDraw, 0.5)) ms, p95 \(percentile(coldDraw, 0.95)) ms, max \(coldDraw.max() ?? 0) ms
            scroll through all rows, full redraw each step of \(step) rows (n=\(scrolling.count)): median \(percentile(scrolling, 0.5)) ms, p95 \(percentile(scrolling, 0.95)) ms, max \(scrolling.max() ?? 0) ms at step \(scrolling.firstIndex(of: scrolling.max() ?? 0) ?? 0), over 8 ms: \(scrolling.filter { $0 > 8 }.count)
            the same, `draw` alone: median \(percentile(scrollingDraw, 0.5)) ms, p95 \(percentile(scrollingDraw, 0.95)) ms, max \(scrollingDraw.max() ?? 0) ms at step \(scrollingDraw.firstIndex(of: scrollingDraw.max() ?? 0) ?? 0), over 6 ms: \(scrollingDraw.filter { $0 > 6 }.count)
            one-row strip while scrolling (n=\(strips.count)): median \(percentile(strips, 0.5)) ms, max \(strips.max() ?? 0) ms
            marks cached \(view.markCache.count), \(footprint())


            """
        }
        try report.write(toFile: Self.out + "/draw-report.txt", atomically: true, encoding: .utf8)
        print(report)
        controller.window?.close()
    }

    /// Main thread time of find in a large file: opening the bar, every keystroke, every step, and `draw` with the highlights on.
    @Test(.enabled(if: repo != nil)) func findTimeOnTenThousandLines() async throws {
        let folder = try #require(Self.repo)
        let path = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_FILE"] ?? "src/ten.ts"
        let client = try await GitClient.open(URL(fileURLWithPath: folder))
        let loaded = try await client.load(ChangedFile(path: path, status: .modified), since: try await client.headRevision())
        func milliseconds(_ work: () -> Void) -> Double {
            let start = ContinuousClock.now
            work()
            return Double((ContinuousClock.now - start).components.attoseconds) / 1e15
        }
        var report = ""
        for mode in DiffMode.allCases {
            let fixture = CodeFixture(width: 720, height: 900)
            fixture.controller.mode = mode
            fixture.controller.apply(selection: ChangedFile(path: path, status: .modified), loaded: loaded, hasChanges: true)
            let hasColors = Language(path: path) != nil
            #expect(await waitUntil { !fixture.codeView.rows.isEmpty && (!hasColors || fixture.codeView.colorSource?(.new, 0..<1).first?.isEmpty == false) })
            let view = fixture.codeView
            let opening = milliseconds { fixture.controller.openFind() }
            let editor = try #require(fixture.controller.findBar.field.currentEditor() as? NSTextView)
            var keys: [String] = []
            for typed in ["e", "ex", "exp", "expo", "expor", "export", "đ", "đư", "đườ", "đường", " "] {
                editor.selectAll(nil)
                let time = milliseconds { editor.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0)) }
                keys.append("\(typed) \(fixture.controller.findBar.count) \(String(format: "%.1f", time))")
            }
            editor.selectAll(nil)
            editor.insertText("e", replacementRange: NSRange(location: NSNotFound, length: 0))
            let steps = (0..<200).map { _ in milliseconds { fixture.controller.stepFind(.next) } }
            let visible = view.visibleRect
            let context = CGContext(data: nil, width: Int(visible.width) * 2, height: Int(visible.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            func draws(_ rows: [Int]) -> [Double] {
                rows.map { row in
                    view.scrollToRow(row)
                    return autoreleasepool {
                        context.saveGState()
                        defer { context.restoreGState() }
                        context.translateBy(x: 0, y: visible.height * 2)
                        context.scaleBy(x: 2, y: -2)
                        context.translateBy(x: -view.visibleRect.minX, y: -view.visibleRect.minY)
                        NSGraphicsContext.saveGraphicsState()
                        defer { NSGraphicsContext.restoreGraphicsState() }
                        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                        return milliseconds { view.draw(view.visibleRect) }
                    }
                }
            }
            let jumps = (0..<200).map { _ in Int.random(in: 0..<max(1, view.rows.count - 60)) }
            let scroll = Array(stride(from: 0, to: max(1, view.rows.count - 60), by: 3))
            let (with, scrollWith) = (draws(jumps), draws(scroll))
            fixture.controller.closeFind()
            let (without, scrollWithout) = (draws(jumps), draws(scroll))
            func line(_ values: [Double]) -> String {
                String(format: "median %.1f, p95 %.1f, max %.1f", percentile(values, 0.5), percentile(values, 0.95), values.max() ?? 0)
            }
            report += """
            \(mode.rawValue): open the bar \(String(format: "%.1f", opening)) ms; keystrokes (text count ms): \(keys.joined(separator: " | "))
              step: \(line(steps)); random places, `draw` with "e" marked: \(line(with)); without: \(line(without))
              scrolling through all rows by 3 (n=\(scroll.count)), `draw` with "e" marked: \(line(scrollWith)), over 8 ms: \(scrollWith.filter { $0 > 8 }.count); without: \(line(scrollWithout))

            """
        }
        try report.write(toFile: Self.out + "/find-report.txt", atomically: true, encoding: .utf8)
        print(report)
    }

    @Test(.enabled(if: repo != nil)) func searchTimeInALargeRepository() async throws {
        let client = try await GitClient.open(URL(fileURLWithPath: try #require(Self.repo)))
        var report = ""
        for text in ["nowhere", "e"] {
            var times: [Double] = []
            var count = 0
            for _ in 0..<9 {
                let start = ContinuousClock.now
                count = try await client.search(text, limit: 501).count
                let time = (ContinuousClock.now - start).components
                times.append(Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15)
            }
            report += "SEARCH \(text): \(count) results, median \(Int(percentile(times, 0.5))) ms, min \(Int(times.min() ?? 0)), max \(Int(times.max() ?? 0))\n"
        }
        print(report)
    }

    /// Pictures of the search panel, the find bar and the baseline control in a real window, which no key or click can reach
    /// from outside. The last one waits until somebody commits in the repository.
    @Test(.enabled(if: repo != nil)) func picturesOfSearchFindAndBaseline() async throws {
        let folder = try #require(Self.repo)
        let environment = ProcessInfo.processInfo.environment
        let name = environment["VIBEDIFF_CHECK_LIGHT"] == nil ? "" : "-light"
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let storage = MemoryStorage()
        WindowLayoutStore(storage: storage).sideCollapsed = true
        storage.write(NSStringFromRect(NSRect(x: 80, y: 80, width: 1280, height: 800)), "VibeDiff.windowFrame")
        let controller = ProjectWindowController(folder: URL(fileURLWithPath: folder), startupCommand: nil, chat: WindowFixture.noClaude, storage: storage)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: name.isEmpty ? .darkAqua : .aqua)
        controller.showWindow(nil)
        window.orderFrontRegardless()
        defer { window.close() }
        let view = controller.code.codeView
        #expect(await waitUntil { !view.rows.isEmpty })
        controller.model.selection = controller.model.files.first { $0.path.hasSuffix("cart.ts") }
        #expect(await waitUntil { controller.code.headerPath.hasSuffix("cart.ts") && !view.rows.isEmpty })
        func picture(_ file: String) async {
            await pump(0.7)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l\(window.windowNumber)", "\(Self.out)/\(file)\(name).png"]
            try? process.run()
            process.waitUntilExit()
        }
        func type(_ text: String) {
            (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        controller.showSearchPanel(nil)
        type("price")
        #expect(await waitUntil { if case .found = controller.searchPanel.state { true } else { false } })
        await picture("task-10-search")
        controller.searchPanel.close(restoringFocus: true)

        controller.showFindBar(nil)
        type("total")
        await picture("task-10-find")
        code(controller, .split)
        await picture("task-10-find-split")
        controller.code.closeFind()
        code(controller, .unified)

        controller.model.open(path: "src/menu.ts", line: 12)
        #expect(await waitUntil { view.markedLine != nil })
        await picture("task-10-opened")
        controller.model.selection = controller.model.files.first

        print("WAITING FOR A COMMIT")
        #expect(await waitUntil(120) { controller.model.files.isEmpty })
        await picture("task-10-baseline-hint")
        controller.baselineControl.selectItem(at: 1)
        _ = controller.baselineControl.sendAction(controller.baselineControl.action, to: controller.baselineControl.target)
        #expect(await waitUntil { !controller.model.files.isEmpty && !view.rows.isEmpty })
        print("AFTER THE COMMIT, SINCE OPENED:", controller.model.files.map(\.path), controller.baselineControl.toolTip ?? "")
        await picture("task-10-baseline")
    }

    private func code(_ controller: ProjectWindowController, _ mode: DiffMode) {
        let item = NSMenuItem()
        item.tag = DiffMode.allCases.firstIndex(of: mode) ?? 0
        controller.chooseMode(item)
    }

    /// Renders the code pane of the given file in light and dark into PNG files.
    @Test(.enabled(if: repo != nil)) func renderCodePane() async throws {
        let folder = try #require(Self.repo)
        let path = ProcessInfo.processInfo.environment["VIBEDIFF_CHECK_FILE"] ?? "src/mod.swift"
        let fixture = CodeFixture(width: 900, height: 600)
        let client = try await GitClient.open(URL(fileURLWithPath: folder))
        let base = try await client.headRevision()
        let file = try #require(try await client.changedFiles(since: base).first { $0.path == path })
        fixture.controller.apply(selection: file, loaded: try await client.load(file, since: base), hasChanges: true)
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty && (Language(path: path) == nil || fixture.codeView.colorSource?(.new, 0..<1).first?.isEmpty == false) })
        print("SCROLL", fixture.codeView.firstVisibleRow, fixture.codeView.firstVisibleOffset, fixture.codeView.frame, fixture.codeView.visibleRect, fixture.controller.scrollView.frame)
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            fixture.window.appearance = NSAppearance(named: appearance)
            fixture.window.contentView?.layoutSubtreeIfNeeded()
            let view = try #require(fixture.window.contentView)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Self.out + "/pane-\(name).png"))
        }
    }

    /// Edits the open file above the visible area from outside and checks that the text stays where it is.
    @Test(.enabled(if: repo != nil)) func externalEditAboveTheVisibleAreaDoesNotMoveText() async throws {
        let folder = try #require(Self.repo)
        let controller = ProjectWindowController(folder: URL(fileURLWithPath: folder), startupCommand: nil, chat: WindowFixture.noClaude, storage: MemoryStorage())
        controller.window?.alphaValue = 0.01
        controller.showWindow(nil)
        controller.model.selection = ChangedFile(path: "src/ten.swift", status: .modified)
        #expect(await waitUntil { if case .diff = controller.model.loaded { true } else { false } })
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let view = controller.code.codeView
        view.scrollToRow(1200, offset: 7)
        let before = view.visibleText
        let url = URL(fileURLWithPath: folder + "/src/ten.swift")
        let original = try String(contentsOf: url, encoding: .utf8)
        defer { try? original.write(to: url, atomically: true, encoding: .utf8) }
        let edited = "// added above 1\n// added above 2\n// added above 3\n" + original.replacingOccurrences(of: "func item5() ->", with: "func item5renamed() ->")
        try edited.write(to: url, atomically: true, encoding: .utf8)
        #expect(await waitUntil { view.rows.count != 0 && controller.code.headerCounts.string != "" && view.diff?.new.count == 10003 })
        #expect(view.visibleText == before)
        #expect(view.firstVisibleOffset == 7)
        print("EXTERNAL EDIT: visible text identical =", view.visibleText == before, "offset", view.firstVisibleOffset)
        controller.window?.close()
    }
}
