import AppKit
import CoreText
import Foundation
import Testing
import VibeDiffCore
@testable import VibeDiff

nonisolated private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var cancelled: [Bool] = []
    var value: Int { lock.withLock { count } }
    var cancellations: [Bool] { lock.withLock { cancelled } }
    func hit() { lock.withLock { count += 1 } }
    func record(cancelled value: Bool) { lock.withLock { cancelled.append(value) } }
}

/// Blocks every parse that reaches it until `open()`; later parses pass at once.
nonisolated private final class Gate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func wait() { semaphore.wait(); semaphore.signal() }
    func open() { semaphore.signal() }
}

@Suite(.serialized) @MainActor
struct SyntaxColorsTests {
    /// One changed line in the middle; `removed` decides whether the old text has a line of its own.
    private static func diff(_ before: String, _ after: String, removed: Bool = true) -> FileDiff {
        FileDiff(old: TextLines(before), new: TextLines(after),
                 hunks: [Hunk(old: removed ? 1..<2 : 1..<1, new: 1..<2)])
    }

    private let v1 = SyntaxColorsTests.diff("let a = 1\nlet b = 2\nlet c = 3\n", "let a = 1\nconst b = 2 // x\nlet c = 3\n")

    private func diff(_ before: String, _ after: String, removed: Bool = true) -> FileDiff {
        Self.diff(before, after, removed: removed)
    }

    private func slow(_ counter: Counter, delay: TimeInterval = 0.4, gate: Gate? = nil) -> SyntaxColors.Parse {
        { lines, language in
            counter.hit()
            if let gate { gate.wait() } else { Thread.sleep(forTimeInterval: delay) }
            counter.record(cancelled: Task.isCancelled)
            return SyntaxTree(lines, language: language)
        }
    }

    private func counting(_ counter: Counter) -> SyntaxColors.Parse {
        { lines, language in
            counter.hit()
            return SyntaxTree(lines, language: language)
        }
    }

    private func colored(_ fixture: CodeFixture, _ side: LineSide, _ line: Int) -> Bool {
        !(fixture.codeView.colorSource?(side, line..<(line + 1)).first?.isEmpty ?? true)
    }

    @Test func bothSidesGetColorsBeforeTheDiffAppears() async {
        let fixture = CodeFixture()
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        #expect(colored(fixture, .new, 1) && colored(fixture, .old, 1))
        #expect(fixture.syntax.hasTrees)
    }

    @Test func refreshingTheShownFileNeverShowsItWithoutColors() async {
        let fixture = CodeFixture()
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        for round in 0..<15 {
            let next = diff("let a = 1\nlet b = 2\nlet c = 3\n", "let a = \(round)\nconst b = \(round) // x\nlet c = 3\n")
            fixture.show(next, path: "a.ts")
            // Polls fast: the new text must never be on screen before its colors.
            let deadline = ContinuousClock.now + .seconds(5)
            while fixture.codeView.diff?.new != next.new, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
            #expect(fixture.codeView.diff?.new == next.new)
            #expect(colored(fixture, .new, 1), "round \(round)")
        }
    }

    @Test func aSlowParseShowsPlainTextAfterTheWaitLimitAndColorsLater() async {
        let counter = Counter()
        let gate = Gate()
        defer { gate.open() }
        let fixture = CodeFixture(syntax: SyntaxColors(parse: slow(counter, gate: gate)))
        let start = ContinuousClock.now
        fixture.show(v1, path: "a.ts")
        #expect(fixture.codeView.rows.isEmpty)
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        let shown = ContinuousClock.now - start
        #expect(shown > .milliseconds(40), "shown after \(shown)")
        // The parse is still blocked here, so plain text proves the rows did not wait for it.
        #expect(!colored(fixture, .new, 1))
        gate.open()
        #expect(await waitUntil { colored(fixture, .new, 1) })
    }

    @Test func goingBackToTheShownFileWhileAnotherParsesColorsItsCachedRows() async {
        let parse: SyntaxColors.Parse = { lines, language in
            if lines.text.contains("SLOW") { Thread.sleep(forTimeInterval: 0.6) }
            return SyntaxTree(lines, language: language)
        }
        let fixture = CodeFixture(syntax: SyntaxColors(parse: parse))
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })

        fixture.codeView.invalidateColors()
        fixture.show(diff("let a = 1\nlet b = 2 // SLOW\n", "let a = 1\nconst b = 3 // SLOW\n"), path: "b.ts")
        // Its trees are gone now; a draw caches the rows of the first file without colors.
        fixture.draw()
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { colored(fixture, .new, 1) })
        await pump(0.2)
        fixture.draw()
        let row = fixture.codeView.rows.firstIndex { if case .added(1) = $0 { true } else { false } }!
        let line = fixture.codeView.displayLine(row)!.line
        #expect(CFArrayGetCount(CTLineGetGlyphRuns(line)) > 1, "the cached line has no colors")
    }

    @Test func largeFilesAreShownAtOnceAndColoredLater() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: slow(counter, delay: 0.3)))
        let big = CodeFixture.diff(count: SyntaxColors.waitLines + 500, changed: [10])
        fixture.show(big, path: "big.ts")
        #expect(!fixture.codeView.rows.isEmpty)
        #expect(!colored(fixture, .new, 10))
        #expect(await waitUntil { colored(fixture, .new, 10) })
    }

    @Test func aSupersededParseIsCancelledAndNeverShown() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: slow(counter, delay: 0.3)))
        fixture.show(diff("x\n// old\n", "x\n// first\n"), path: "a.ts")
        fixture.show(diff("y\nlet old = 1\n", "y\nlet second = 2\n"), path: "b.ts")
        #expect(await waitUntil { colored(fixture, .new, 1) })
        #expect(fixture.codeView.diff?.new.text.contains("second") == true)
        // The comment of the first file would color all of line 1 as one range.
        let ranges = fixture.codeView.colorSource?(.new, 1..<2).first ?? []
        #expect(ranges.first?.range.lowerBound == 0 && ranges.first?.range.upperBound == 3)
        await pump(0.5)
        #expect(counter.cancellations.contains(true))
    }

    @Test func theSameDiffShownAgainDoesNotCancelTheParseInFlight() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: slow(counter, delay: 0.3)))
        let big = CodeFixture.diff(count: SyntaxColors.waitLines + 500, changed: [10])
        fixture.show(big, path: "big.ts")
        #expect(!fixture.codeView.rows.isEmpty)
        for _ in 0..<3 {
            await pump(0.05)
            fixture.show(big, path: "big.ts")
        }
        #expect(await waitUntil { colored(fixture, .new, 10) })
        #expect(!counter.cancellations.contains(true))
        // The same holds for an ordinary file whose parse outlasts the wait limit.
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { fixture.codeView.diff?.new == v1.new })
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { colored(fixture, .new, 1) })
        #expect(!counter.cancellations.contains(true))
    }

    @Test func goingBackToTheShownVersionDropsTheWaitingOneAndKeepsTheColors() async {
        let counter = Counter()
        let parse: SyntaxColors.Parse = { lines, language in
            counter.hit()
            if lines.text.contains("SLOW") { Thread.sleep(forTimeInterval: 0.6) }
            counter.record(cancelled: Task.isCancelled)
            return SyntaxTree(lines, language: language)
        }
        let fixture = CodeFixture(syntax: SyntaxColors(parse: parse))
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { colored(fixture, .new, 1) })
        let hits = counter.value
        fixture.show(diff("let a = 1\nlet b = 2\nlet c = 3\n", "let a = 1\nconst b = 2 // SLOW\nlet c = 3\n"), path: "a.ts")
        fixture.show(v1, path: "a.ts")
        await pump(1.0)
        #expect(fixture.codeView.diff?.new == v1.new)
        #expect(colored(fixture, .new, 1) && colored(fixture, .old, 1))
        #expect(counter.value == hits + 1, "the shown version was parsed again")
        #expect(counter.cancellations.last == true || counter.cancellations.suffix(2).contains(true))
    }

    @Test func goingBackWhileTheShownVersionIsStillParsingParsesItAgain() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: slow(counter, delay: 0.3)))
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { fixture.codeView.diff?.new == v1.new })
        let next = diff("let a = 1\nlet b = 2\nlet c = 3\n", "let a = 1\nconst b = 9 // y\nlet c = 3\n")
        fixture.show(next, path: "a.ts")
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { colored(fixture, .new, 1) })
        #expect(fixture.codeView.diff?.new == v1.new)
    }

    @Test func theOldSideIsParsedOnlyWhenLinesWereRemoved() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: counting(counter)))
        fixture.show(diff("let a = 1\nlet c = 3\n", "let a = 1\nlet b = 2\nlet c = 3\n", removed: false), path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        #expect(counter.value == 1)
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { counter.value == 3 })
    }

    @Test func theOldTreeIsKeptWhileOnlyTheNewTextChanges() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: counting(counter)))
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { !fixture.codeView.rows.isEmpty })
        #expect(counter.value == 2)
        fixture.show(diff("let a = 1\nlet b = 2\nlet c = 3\n", "let a = 1\nconst b = 3 // y\nlet c = 3\n"), path: "a.ts")
        #expect(await waitUntil { fixture.codeView.diff?.new.text.contains("// y") == true })
        #expect(counter.value == 3)
        #expect(colored(fixture, .old, 1) && colored(fixture, .new, 1))
    }

    @Test func unknownLanguagesAndHugeFilesAreNotParsed() async {
        let counter = Counter()
        let fixture = CodeFixture(syntax: SyntaxColors(parse: counting(counter)))
        fixture.show(v1, path: "notes.md")
        #expect(!fixture.codeView.rows.isEmpty)
        let huge = String(repeating: "let a = 1\n", count: SyntaxTree.byteLimit / 10 + 100)
        fixture.show(FileDiff(old: TextLines(huge), new: TextLines(huge + "x\n"), hunks: [Hunk(old: 0..<0, new: (SyntaxTree.byteLimit / 10 + 100)..<(SyntaxTree.byteLimit / 10 + 101))]), path: "big.ts")
        #expect(await waitUntil { fixture.codeView.diff?.new.text.hasSuffix("x\n") == true })
        #expect(counter.value == 0)
        #expect(!fixture.syntax.hasTrees)
    }

    @Test func leavingTheFileDropsTheTrees() async {
        let fixture = CodeFixture()
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { fixture.syntax.hasTrees })
        fixture.controller.apply(selection: nil, loaded: nil, hasChanges: true)
        #expect(!fixture.syntax.hasTrees)
    }

    @Test func switchingToAnotherFileNeverShowsTheColorsOfTheFirst() async {
        let fixture = CodeFixture()
        fixture.show(v1, path: "a.ts")
        #expect(await waitUntil { colored(fixture, .new, 1) })
        fixture.show(diff("1\nplain\n", "1\nplain two\n"), path: "notes.txt")
        #expect(await waitUntil { fixture.codeView.diff?.new.text.contains("plain two") == true })
        #expect(!colored(fixture, .new, 1) && !fixture.syntax.hasTrees)
    }
}
