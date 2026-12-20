import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) struct ProjectSearchTests {
    private func match(_ path: String, _ line: Int, _ text: String) -> SearchMatch { SearchMatch(path: path, line: line, text: text) }

    private func client(_ files: [String: String]) async throws -> (TemporaryRepo, GitClient) {
        let repo = try TemporaryRepo()
        for (path, text) in files { try repo.write(path, text) }
        return (repo, try await GitClient.open(repo.root))
    }

    /// Live processes whose arguments contain `marker`, seen from outside.
    private func processes(_ marker: String) throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "stat=,args="]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.contains(marker) && !$0.hasPrefix("Z") }.count
    }

    // MARK: What is searched for

    @Test func emptyTextStartsNoGit() async throws {
        let layout = RepoLayout(root: URL(fileURLWithPath: "/nowhere"), gitDirectory: URL(fileURLWithPath: "/nowhere"), commonDirectory: URL(fileURLWithPath: "/nowhere"))
        let client = GitClient(layout: layout)
        for text in ["", "  \t", "\n", "\ntotal"] { #expect(try await client.search(text).isEmpty) }
        await #expect(throws: GitError.self) { try await client.search("a") }
    }

    @Test func onlyTheFirstLineIsSearched() async throws {
        let (repo, client) = try await client(["a.ts": "one\ntwo\none two\n"])
        defer { withExtendedLifetime(repo) {} }
        #expect(try await client.search("one\ntwo").map(\.line) == [1, 3])
        #expect(try await client.search("one\r\ntwo").map(\.line) == [1, 3])
    }

    @Test func aCapitalLetterMakesCaseCount() async throws {
        let (repo, client) = try await client(["a.ts": "Total\ntotal\nTOTAL\n", "b.ts": "Đường phố\nđường đi\n"])
        defer { withExtendedLifetime(repo) {} }
        #expect(try await client.search("total").map(\.line) == [1, 2, 3])
        #expect(try await client.search("Total").map(\.line) == [1])
        #expect(try await client.search("đường").map(\.line) == [1, 2])
        #expect(try await client.search("Đường").map(\.line) == [1])
    }

    @Test func rangesFollowTheSameRule() throws {
        func found(_ typed: String, _ text: String) -> [String] { SearchQuery(typed)!.ranges(in: text).map { String(text[$0]) } }
        #expect(found("aa", "aAaaa") == ["aA", "aa"])
        #expect(found("Aa", "aAaaa") == ["Aa"])
        #expect(found("a.b", "a.b axb") == ["a.b"])
        #expect(found("đi", "ĐI đi 👍đi") == ["ĐI", "đi", "đi"])
    }

    @Test func caseWordsAndRegex() async throws {
        let (repo, client) = try await client(["a.ts": "Total\ntotal\nsubtotals\ntotal(1)\ntotal(22)\n"])
        defer { withExtendedLifetime(repo) {} }
        func found(_ text: String, _ set: (inout SearchOptions) -> Void = { _ in }) async throws -> [Int] {
            var options = SearchOptions()
            set(&options)
            let matches = try await client.search(text, options: options)
            // What git finds can also be marked.
            for match in matches { #expect(SearchQuery(text, options: options)?.ranges(in: match.text).isEmpty == false, "\(match.text)") }
            return matches.map(\.line)
        }
        #expect(try await found("Total") == [1, 2, 3, 4, 5])
        #expect(try await found("Total") { $0.matchesCase = true } == [1])
        #expect(try await found("total") { $0.wholeWords = true } == [1, 2, 4, 5])
        #expect(try await found(#"total\(\d{2}\)"#) { $0.isRegex = true } == [5])
        #expect(try await found(#"total\(\d"#) == [])
        await #expect(throws: GitError.self) { try await found("total(") { $0.isRegex = true } }
    }

    @Test func maskAndFolder() async throws {
        let (repo, client) = try await client(["a.ts": "x\n", "a.test.ts": "x\n", "b.css": "x\n", "src/c.TS": "x\n", "src/deep/d.ts": "x\n", "src/deep/[e]/f.ts": "x\n", "src2/g.ts": "x\n", "out/h.ts": "x\n", ".gitignore": "out\n"])
        try repo.git("add", "-f", "out/h.ts")
        func found(_ mask: String, _ folder: String = "") async throws -> [String] {
            var options = SearchOptions()
            (options.mask, options.folder) = (mask, folder)
            let paths = try await client.search("x", options: options).map(\.path)
            #expect(paths.allSatisfy(options.accepts))
            return paths
        }
        #expect(try await found("*.ts") == ["a.test.ts", "a.ts", "out/h.ts", "src/c.TS", "src/deep/[e]/f.ts", "src/deep/d.ts", "src2/g.ts"])
        #expect(try await found("*.ts, !*.test.ts", "/") == ["a.ts", "out/h.ts", "src/c.TS", "src/deep/[e]/f.ts", "src/deep/d.ts", "src2/g.ts"])
        #expect(try await found("*.css,a.ts") == ["a.ts", "b.css"])
        #expect(try await found("!*.ts") == ["b.css"])
        #expect(try await found("", "src") == ["src/c.TS", "src/deep/[e]/f.ts", "src/deep/d.ts"])
        #expect(try await found("*.ts", "src/deep/") == ["src/deep/[e]/f.ts", "src/deep/d.ts"])
        #expect(try await found("", "src/deep/[e]") == ["src/deep/[e]/f.ts"])
    }

    // MARK: Output

    @Test func unusualNamesComeThroughWhole() async throws {
        let names = ["a b.ts", "q\"uote'.ts", "co:12:lon.ts", "new\nline.ts", "thư mục/tệp mới.ts", "-dash.ts", "[id].ts"]
        let (repo, client) = try await client(Dictionary(uniqueKeysWithValues: names.map { ($0, "x\nneedle\n") }))
        let expected = Set(names)
        #expect(Set(try await client.search("needle").map(\.path)) == expected)
        try repo.commitAll()
        let tracked = try await client.search("needle")
        #expect(Set(tracked.map(\.path)) == expected && tracked.allSatisfy { $0.line == 2 && $0.text == "needle" })
    }

    @Test func subfolderSearchesTheWholeRepository() async throws {
        let repo = try TemporaryRepo()
        try repo.write("top.ts", "needle\n")
        try repo.write("src/deep/low.ts", "needle\n")
        let client = try await GitClient.open(repo.url("src/deep"))
        #expect(try await client.search("needle").map(\.path) == ["src/deep/low.ts", "top.ts"])
    }

    @Test func trackedFilesThatAnIgnoreRuleMatchesAreFound() async throws {
        let names = ["dist/tracked.js", "src/[id].gen.ts", "thư mục/tệp.gen.ts", "new\nline.gen.ts", "-dash.gen.ts", ":(top)z.gen.ts"]
        let (repo, client) = try await client(Dictionary(uniqueKeysWithValues: names.map { ($0, "needle\n") }))
        try repo.write(".gitignore", "dist/\n*.gen.ts\n")
        try repo.write("dist/loose.js", "needle\n")
        try repo.write("a.ts", "needle\n")
        try repo.write("src/z.ts", "needle\n")
        try repo.git("add", "a.ts")
        for name in names { try repo.git("--literal-pathspecs", "add", "-f", "--", name) }
        let found = try await client.search("needle")
        let expected = (names + ["a.ts", "src/z.ts"]).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        #expect(found.map(\.path) == expected)
        // One limit and one order over both kinds of files.
        for limit in 1...8 { #expect(try await client.search("needle", limit: limit) == Array(found.prefix(limit)), "limit \(limit)") }
        #expect(try await client.search("nowhere").isEmpty)
    }

    @Test func anIgnoredFileInAConflictIsFoundOnce() async throws {
        let repo = try TemporaryRepo()
        try repo.write("x.gen.ts", "base\n")
        try repo.write(".gitignore", "*.gen.ts\n")
        try repo.git("add", "-f", ".")
        try repo.git("commit", "-q", "-m", "base")
        try repo.git("checkout", "-q", "-b", "other")
        try repo.write("x.gen.ts", "needle other\n")
        try repo.git("commit", "-q", "-a", "-m", "other")
        try repo.git("checkout", "-q", "main")
        try repo.write("x.gen.ts", "needle main\n")
        try repo.git("commit", "-q", "-a", "-m", "main")
        try repo.git("merge", "other", allowFailure: true)
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("needle").map(\.text) == ["needle main", "needle other"])
    }

    @Test func aVeryLongListOfPathsIsSplit() async throws {
        let batches = GitClient.batches((0..<100).map { "file\($0)" }, bytes: 100)
        #expect(batches.count > 5 && batches.flatMap { $0 } == (0..<100).map { "file\($0)" })
        #expect(GitClient.batches(["a", String(repeating: "x", count: 500), "b"], bytes: 100).map(\.count) == [1, 1, 1])
        #expect(GitClient.batches([]).isEmpty)

        // More than the system takes as arguments of one process.
        let repo = try TemporaryRepo()
        let folder = String(repeating: "long-folder-name/", count: 12)
        try repo.write(".gitignore", "*.gen\n")
        for index in 0..<6000 { try repo.write("\(folder)\(String(format: "%05d", index)).gen", index % 1000 == 0 ? "needle\n" : "x\n") }
        try repo.git("add", "-f", ".")
        let client = try await GitClient.open(repo.root)
        #expect(try await client.search("needle").map { $0.path.suffix(9) } == (0..<6).map { "0\($0)000.gen" })
    }

    @Test func gitConfigDoesNotChangeTheOutput() async throws {
        let (repo, client) = try await client(["a.ts": "needle (x)\n"])
        let expected = [match("a.ts", 1, "needle (x)")]
        for (key, value) in [("color.ui", "always"), ("color.grep", "always"), ("grep.column", "true"), ("grep.lineNumber", "false"),
                             ("grep.patternType", "perl"), ("submodule.recurse", "true"), ("grep.threads", "1")] {
            try repo.git("config", key, value)
            #expect(try await client.search("needle (") == expected, "\(key)")
        }
    }

    @Test func carriageReturnsTabsEmojiAndOtherEncodings() async throws {
        let (repo, client) = try await client(["a.ts": "first\r\n\tlet needle = '👍🏽'\r\n", "empty.ts": ""])
        try Data("caf".utf8 + [0xE9] + " needle\n".utf8).write(to: repo.url("b.txt"))
        #expect(try await client.search("needle") == [match("a.ts", 2, "\tlet needle = '👍🏽'"), match("b.txt", 1, "caf\u{FFFD} needle")])
        #expect(try await client.search("'👍🏽'").map(\.line) == [2])
        #expect(try await client.search("\tlet").map(\.line) == [2])
    }

    @Test func longLinesAreCutAroundTheMatch() async throws {
        let filler = String(repeating: "ế", count: 4000)
        let (repo, client) = try await client(["a.js": filler + "needle" + filler + "\nneedle" + filler + "\n" + filler + "needle\n", "b.js": String(repeating: "x", count: 250) + "needle\n"])
        defer { withExtendedLifetime(repo) {} }
        let found = try await client.search("needle")
        #expect(found.count == 4)
        for one in found.prefix(3) {
            #expect(one.text.count <= 302 && one.text.contains("needle") && !one.text.contains("\u{FFFD}"), "\(one.text.count)")
        }
        #expect(found[0].text.hasPrefix("\u{2026}ế") && found[0].text.hasSuffix("ế\u{2026}"))
        #expect(found[1].text.hasPrefix("needle") && found[1].text.hasSuffix("\u{2026}"))
        #expect(found[2].text.hasPrefix("\u{2026}") && found[2].text.hasSuffix("needle"))
        #expect(found[3].text.count == 256)
    }

    // MARK: The parser

    @Test func recordsMayArriveInAnyPieces() {
        let bytes = Data("a b.ts\u{0}12\u{0}5\u{0}let x\r\nnew\nline\u{0}3\u{0}1\u{0}x\u{0}y\nc\u{0}1\u{0}1\u{0}x\n".utf8)
        let expected = [match("a b.ts", 12, "let x"), match("new\nline", 3, "x\u{0}y"), match("c", 1, "x")]
        for size in 1...bytes.count {
            var parser = GrepParser(limit: 10, matchBytes: 1)
            for start in stride(from: 0, to: bytes.count, by: size) { parser.take(bytes[start..<min(start + size, bytes.count)]) }
            #expect(parser.matches == expected, "pieces of \(size)")
        }
    }

    @Test func theParserKeepsOnlyTheLimitAndAWindowOfALongLine() {
        var parser = GrepParser(limit: 2, matchBytes: 1)
        parser.take(Data("a\u{0}1\u{0}1\u{0}".utf8))
        let piece = Data(repeating: 0x78, count: 1 << 20)
        for _ in 0..<20 { parser.take(piece) }
        #expect(parser.heldBytes < 10_000)
        // The answer tells git's reader whether to go on.
        let wantsMore = [parser.take(Data("\n".utf8)), parser.take(Data("a\u{0}2\u{0}1\u{0}x\na\u{0}3\u{0}1\u{0}x\n".utf8))]
        #expect(wantsMore == [true, false])
        #expect(parser.matches.map(\.line) == [1, 2] && parser.isFull)
    }

    // MARK: Ending git

    @Test func theLimitEndsGit() async throws {
        let marker = "n\(UUID().uuidString.prefix(8).lowercased())"
        let repo = try TemporaryRepo()
        // Far more output than a pipe holds, so git would block for good if it were left alone.
        for index in 0..<20 { try repo.write("f\(index).ts", String(repeating: marker + "\n", count: 20_000)) }
        let client = try await GitClient.open(repo.root)
        let found = try await client.search(marker, limit: 501)
        #expect(found.count == 501)
        #expect(try processes(marker) == 0)
        #expect(try await client.search(marker, limit: 0).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func havingEnoughEndsAnEndlessProgram() async throws {
        let marker = "vibediff-\(UUID().uuidString)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        process.arguments = [marker]
        let result = try await ProcessStream.run(process, into: 0) { count, data in
            count += data.count
            return count < 100_000
        }
        #expect(result.state >= 100_000 && result.state < 300_000 && result.status == nil)
        #expect(try processes(marker) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func muchErrorOutputDoesNotStallTheProgram() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "head -c 1000000 /dev/zero | tr '\\0' x >&2; echo done; exit 3"]
        let result = try await ProcessStream.run(process, into: Data()) { data, piece in
            data.append(piece)
            return true
        }
        #expect(result.errors.count == 1_000_000 && result.status == 3 && String(decoding: result.state, as: UTF8.self) == "done\n")
    }

    @Test(.timeLimit(.minutes(1))) func cancellingDuringTheLaunchDoesNotWaitAndStillEndsTheProcess() async throws {
        let marker = "vibediff-\(UUID().uuidString)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        process.arguments = [marker]
        let launching = DispatchSemaphore(value: 0)
        let goOn = DispatchSemaphore(value: 0)
        let task = Task.detached {
            try await ProcessStream.run(process, into: 0, launch: { process in
                launching.signal()
                // A slow launch; it ends by itself so a cancel that waits for it fails the test instead of hanging.
                _ = goOn.wait(timeout: .now() + 3)
                try process.run()
            }) { _, _ in true }
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                launching.wait()
                continuation.resume()
            }
        }
        let start = ContinuousClock.now
        task.cancel()
        #expect(ContinuousClock.now - start < .seconds(1))
        goOn.signal()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try processes(marker) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingEndsTheProcess() async throws {
        let marker = "vibediff-\(UUID().uuidString)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `exec` keeps the marker in the arguments of the process that is ended.
        process.arguments = ["-c", "exec /usr/bin/tail -f /dev/null \(marker)"]
        let task = Task { try await ProcessStream.run(process, into: 0) { _, _ in true } }
        var started = 0
        for _ in 0..<200 where started == 0 {
            try await Task.sleep(for: .milliseconds(20))
            started = try processes(marker)
        }
        #expect(started > 0)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try processes(marker) == 0)
    }

    @Test func cancelledSearchesThrowAndLeaveNoGit() async throws {
        let marker = "n\(UUID().uuidString.prefix(8).lowercased())"
        let repo = try TemporaryRepo()
        for index in 0..<400 { try repo.write("f\(index).txt", String(repeating: "some text that does not match\n", count: 2000)) }
        let client = try await GitClient.open(repo.root)
        var cancelled = 0
        for delay in 0..<12 {
            let task = Task { try await client.search(marker) }
            try await Task.sleep(for: .milliseconds(delay * 2))
            task.cancel()
            do { _ = try await task.value } catch is CancellationError { cancelled += 1 }
        }
        #expect(cancelled > 0)
        #expect(try processes(marker) == 0)
    }

    @Test func filesMayChangeDuringASearch() async throws {
        let repo = try TemporaryRepo()
        for index in 0..<200 { try repo.write("f\(index).txt", "needle\n") }
        let client = try await GitClient.open(repo.root)
        let writer = Task {
            for round in 0..<400 {
                let path = "f\(round % 200).txt"
                if round % 3 == 0 { try? repo.remove(path) } else { try? repo.write(path, "x\nneedle \(round)\n") }
            }
        }
        for _ in 0..<10 { #expect(try await client.search("needle").allSatisfy { $0.text.hasPrefix("needle") }) }
        _ = await writer.value
    }

    @Test func searchNeverWritesTheIndex() async throws {
        let (repo, client) = try await client(["a.ts": "needle\n"])
        try repo.commitAll()
        try repo.write("a.ts", "needle 2\n")
        let index = repo.url(".git/index")
        let before = try Data(contentsOf: index)
        let date = try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date
        _ = try await client.search("needle")
        #expect(try Data(contentsOf: index) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date == date)
    }

    @Test func gitErrorsAreReported() async throws {
        let (repo, client) = try await client(["a.ts": "needle\n"])
        try repo.remove(".git/HEAD")
        await #expect(throws: GitError.self) { try await client.search("needle") }
    }
}
