import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct LineColorTests {
    /// Per line, what is colored: "keyword if".
    private func parts(_ text: String, _ kind: LineColors.Kind) throws -> [[String]] {
        let lines = TextLines(text), colors = try #require(LineColors(lines, kind: kind))
        return colors.spans(in: 0..<lines.count).enumerated().map { index, spans in
            let units = Array(lines[index].utf16)
            #expect(zip(spans, spans.dropFirst()).allSatisfy { $0.utf16Range.upperBound <= $1.utf16Range.lowerBound } && spans.allSatisfy { !$0.utf16Range.isEmpty && $0.utf16Range.upperBound <= units.count })
            return spans.map { "\($0.kind) \(String(decoding: units[$0.utf16Range], as: UTF16.self))" }
        }
    }

    @Test func kinds() {
        #expect(["a/deploy.sh", "x.bash", ".zshrc", "deploy.env.sh"].allSatisfy { LineColors.Kind(path: $0) == .shell } && [".github/workflows/ci.yml", "a.YAML", ".env.yml"].allSatisfy { LineColors.Kind(path: $0) == .yaml })
        #expect([".env", ".env_sample", ".envrc"].allSatisfy { LineColors.Kind(path: $0) == .environment } && LineColors.Kind(path: "a.env.ts") == nil && LineColors.Kind(path: "Makefile") == nil)
        #expect(LineColors.Kind(path: ".husky/pre-commit", firstLine: "#!/usr/bin/env sh") == .shell && LineColors.Kind(path: "tool", firstLine: "#!/usr/bin/env python3") == nil)
    }

    @Test func aShellScript() throws {
        let found = try parts("""
        #!/bin/bash
        export PORT=3000 HOST
        NAME="shop ${1:-dev}" npm run build # for now
        if [ "$#" -lt 2 ]; then echo 'no "name"'; exit 1; fi
        for file in src/*.ts; do
          cp -r "$file" $OUT/a#b && rm x 2>&1 >log &
        done
        start() { total=$(wc -l < a | tr -d " "); }
        case $1 in
          build) make all ;;
        esac
        docker run \\
          image ls
        args=(one two); (( a = 1 << 2 ))
        """, .shell)
        #expect(found[0] == ["comment #!/bin/bash"])
        #expect(found[1] == ["keyword export", "property PORT", "number 3000", "property HOST"])
        #expect(found[2] == ["property NAME", "string \"shop ", "property ${1:-dev}", "string \"", "function npm", "comment # for now"])
        #expect(found[3] == ["keyword if", "string \"", "property $#", "string \"", "number 2", "keyword then", "function echo", "string 'no \"name\"'", "keyword exit", "number 1", "keyword fi"])
        #expect(found[4] == ["keyword for", "keyword in", "keyword do"])
        #expect(found[5] == ["function cp", "string \"", "property $file", "string \"", "property $OUT", "function rm", "number 2", "number 1"])
        #expect(found[7] == ["function start", "property total", "function wc", "function tr", "string \" \""])
        #expect(found[8] == ["keyword case", "property $1", "keyword in"] && found[9] == ["function make"] && found[10] == ["keyword esac"])
        #expect(found[11] == ["function docker"] && found[12].isEmpty)
        #expect(found[13] == ["property args", "number 1", "number 2"])
    }

    @Test func whatGoesOverSeveralLines() throws {
        #expect(try parts("echo \"one\ntwo $A\" three\nls", .shell) == [["function echo", "string \"one"], ["string two ", "property $A", "string \""], ["function ls"]])
        #expect(try parts("cat <<-'END' > a\n\tif $A\n\tEND\ncat <<END\n$A # b\nEND\nls", .shell)
            == [["function cat", "string 'END'"], ["string \tif $A"], ["string \tEND"], ["function cat", "string END"], ["property $A", "string  # b"], ["string END"], ["function ls"]])
        // A window in the middle knows what is above it.
        let colors = try #require(LineColors(TextLines("a='x\nif\n'\nif"), kind: .shell))
        #expect(colors.spans(in: 1..<2) == [[TokenSpan(utf16Range: 0..<2, kind: .string)]] && colors.spans(in: 3..<5).map(\.count) == [1, 0])
    }

    @Test func yaml() throws {
        let found = try parts("""
        --- # shop
        name: Build the shop # now
        on: { push: [main, "dev"], retry: 3 }
        "quoted key": 'it''s'
        url: https://example.com/#top
        env: &base
          DEBUG: true
          PORT: 3000
        steps:
          - uses: actions/checkout@v4
          - run: |
              npm ci
              # no comment

              if: no key
            name: Test
          - <<: *base
          - plain
        text: "one
          two: 2"
        last: ~
        """, .yaml)
        #expect(found[0] == ["keyword ---", "comment # shop"] && found[1] == ["property name", "string Build the shop", "comment # now"])
        #expect(found[2] == ["property on", "property push", "string main", "string \"dev\"", "property retry", "number 3"])
        #expect(found[3] == ["property \"quoted key\"", "string 'it''s'"] && found[4] == ["property url", "string https://example.com/#top"])
        #expect(found[5] == ["property env", "type &base"] && found[6] == ["property DEBUG", "keyword true"] && found[7] == ["property PORT", "number 3000"])
        #expect(found[9] == ["property uses", "string actions/checkout@v4"] && found[10] == ["property run"])
        #expect(found[11] == ["string npm ci"] && found[12] == ["string # no comment"] && found[13].isEmpty && found[14] == ["string if: no key"])
        #expect(found[15] == ["property name", "string Test"] && found[16] == ["property <<", "type *base"] && found[17] == ["string plain"])
        #expect(found[18] == ["property text", "string \"one"] && found[19] == ["string two: 2\""] && found[20] == ["property last", "keyword ~"])
    }

    @Test func whatStartsAShellScript() throws {
        let folder = try TemporaryFolder()
        func command(_ name: String, _ text: String) throws -> [String]? {
            let file = folder.url.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return ShellScript.command(of: file).map { $0.map { $0 == file.path ? "FILE" : $0 } }
        }
        #expect(try command("a b.sh", "#!/usr/bin/env bash\r\necho") == ["/usr/bin/env", "bash", "FILE"])
        #expect(try command("b.sh", "echo") == ["/bin/bash", "FILE"] && command("c.zsh", "") == ["/bin/zsh", "FILE"])
        #expect(ShellScript.command(of: folder.url.appendingPathComponent("gone.sh")) == nil && ShellScript.command(of: folder.url) == nil)
    }

    @Test func theScriptsOfAProject() async throws {
        let repo = try TemporaryRepo()
        for path in ["scripts/deploy.sh", "setup.sh", "old.sh", "a.ts"] { try repo.write(path, "x\n") }
        try repo.git("add", ".")
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent("old.sh"))
        try repo.write("new.sh", "x\n")
        let found = try await GitClient.open(repo.root).scripts(untracked: ["new.sh"])
        #expect(found.files == ["new.sh", "scripts/deploy.sh", "setup.sh"] && found.packages.isEmpty)
    }
}
