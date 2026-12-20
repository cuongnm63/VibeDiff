import Foundation
import Testing
@testable import VibeDiffCore

struct CodeOutlineTests {
    private func outline(_ text: String, _ language: Language = .tsx) throws -> CodeOutline {
        try #require(SyntaxTree(TextLines(text), language: language)).outline
    }

    private func blocks(_ text: String, _ language: Language = .tsx) throws -> [String] {
        try outline(text, language).blocks.map { "\($0.hidden.lowerBound)..<\($0.hidden.upperBound)" + ($0.isFunction ? " f" : "") }
    }

    @Test func functionsFold() throws {
        #expect(try blocks("function a() {\n  b();\n}\n") == ["1..<3 f"])
        #expect(try blocks("function a() { b(); }\n").isEmpty)
        // The arrow is where the body begins.
        #expect(try blocks("function a(\n  b,\n) {\n  c();\n}\n") == ["3..<5 f"])
        #expect(try blocks("const A = () => (\n  <p>\n    x\n  </p>\n);\n") == ["1..<5 f", "2..<4"])
        #expect(try blocks("const a = (b) => {\n  c();\n};\n", .javascript) == ["1..<3 f"])
    }

    @Test func otherBlocksFold() throws {
        #expect(try blocks("class A {\n  b() {\n    c();\n  }\n}\n") == ["1..<5", "2..<4 f"])
        // A line that ends one block and begins the next stays.
        #expect(try blocks("if (a) {\n  b();\n} else {\n  c();\n}\n") == ["1..<2", "3..<5"])
        #expect(try blocks("interface A {\n  b: string;\n}\nenum C {\n  D,\n}\n") == ["1..<3", "4..<6"])
        #expect(try blocks(".a {\n  color: red;\n}\n", .css) == ["1..<3"])
        #expect(try blocks("{\n  \"a\": [\n    1\n  ]\n}\n", .json) == ["1..<5", "2..<4"])
    }

    @Test func theWidestBlockOfALineCounts() throws {
        #expect(try blocks("run({ a: 1 }, () => {\n  b();\n});\n") == ["1..<3 f"])
        #expect(try blocks("const s = { a: {\n  b: 1,\n}, c: 2,\n};\n") == ["1..<4"])
    }

    @Test func definitions() throws {
        let text = """
        export function total() {
          const inner = () => 1;
          return inner();
        }
        export const Card = memo(() => null);
        const plain = 1;
        const sizes = [1].map((a) => a);
        class Cart {
          constructor() {}
          #items = [];
          add(item) {}
          remove = () => {};
        }
        interface Props { a: string }
        type Id = string;
        enum Kind { A }
        export default function () {}
        """
        let found = try outline(text).definitions
        #expect(found.map(\.name) == ["total", "inner", "Card", "plain", "sizes", "Cart", "add", "remove", "Props", "Id", "Kind"])
        #expect(found.map(\.line) == [0, 1, 4, 5, 6, 7, 10, 11, 13, 14, 15])
        #expect(found.filter(\.isMember).map(\.name) == ["add", "remove"])
        #expect(found.filter(\.isValue).map(\.name) == ["plain", "sizes"] && found.filter(\.isExported).map(\.name) == ["total", "Card"])
        #expect(found[0].range == 16..<21 && found[1].range == 8..<13 && found.allSatisfy { !$0.mayBeUsed })
        #expect(found.filter { $0.scope != nil }.map(\.name) == ["inner"])
        #expect(try outline("class A {\n  b = () => {};\n}\n", .javascript).definitions.map(\.name) == ["A", "b"])
    }

    @Test func exportsAndWhatUsesThem() throws {
        func found(_ text: String, _ language: Language = .tsx) throws -> (exported: [String], mayBeUsed: [String]) {
            let found = try outline(text, language).definitions
            return (found.filter(\.isExported).map(\.name), found.filter(\.mayBeUsed).map(\.name))
        }
        #expect(try found("const a = 1, b = 2;\nconst c = 3;\nconst d = 4;\nexport { a, c as e };\n") == (["a", "c"], ["c"]))
        #expect(try found("const a = 1;\nexport default a;\n") == (["a"], ["a"]))
        #expect(try found("export default function Page() {}\nexport const metadata = {};\nconst config = {};\n") == (["Page", "metadata"], ["Page", "metadata"]))
        #expect(try found("function a() {}\nfunction b() {}\nfunction c() {}\nmodule.exports = { a, b: b, d: c };\n", .javascript) == (["a", "b", "c"], ["c"]))
        // A class that inherits gets its methods called from there.
        #expect(try found("class A extends B {\n  render() {}\n}\nclass C {\n  add() {}\n}\n") == ([], ["render"]))
        #expect(try found("declare global {\n  interface Window { a: string }\n}\n") == ([], ["Window"]))
    }

    @Test func functionsInObjects() throws {
        let text = """
        export const api = {
          load: (id: string) =>
            get(id),
          save() {},
          limit: 5,
          'odd-name': () => 1,
          inner: { drop: function () {} },
        } as const;
        const made = create({ hidden: () => 1 });
        function run() {
          const local = { there: () => 1 };
        }
        export default { page: () => 1 };
        """
        let found = try outline(text).definitions
        #expect(found.map(\.name) == ["api", "load", "save", "drop", "made", "run"])
        let members = found.filter(\.isMember)
        #expect(members.map(\.name) == ["load", "save", "drop"] && members.allSatisfy { $0.owner == "api" && !$0.mayBeUsed } && !found[0].isMember)
        #expect(found.map(\.lastLine) == [7, 2, 3, 6, 8, 11] && members[0].range == 2..<6)
    }

    @Test func anEmptyOrBrokenFileIsFine() throws {
        #expect(try outline("").blocks.isEmpty)
        _ = try outline("function a( {\n  }}} ) class {\n <div\n")
    }
}

struct CollapsedRowsTests {
    private func lines(_ count: Int, _ replaced: [Int: String] = [:]) -> TextLines { TextLines((0..<count).map { (replaced[$0] ?? "line \($0)") + "\n" }.joined()) }

    @Test func hidesTheLinesAndKnowsWhereTheyWere() {
        let diff = FileDiff(old: lines(10), new: lines(10), hunks: [])
        let shown = CollapsedRows(diff.fullRows(), of: diff, hiding: [2..<5, 3..<4])
        #expect(shown.rows.compactMap(\.newLine) == [0, 1, 5, 6, 7, 8, 9])
        #expect(shown.blocks.keys.sorted() == [1] && shown.blocks[1]?.hasChanges == false)
        #expect((0...7).map(shown.origin) == [0, 1, 5, 6, 7, 8, 9, 10])
        #expect((0...10).map(shown.row) == [0, 1, 2, 2, 2, 2, 3, 4, 5, 6, 7])
        #expect(shown.lines(hiding: 2) == 2..<5 && shown.lines(hiding: 1) == nil && shown.lines(hiding: 5) == nil)
        let same = CollapsedRows(diff.fullRows(), of: diff, hiding: [])
        #expect(same.rows == same.all && same.origin(of: 4) == 4 && same.row(ofOrigin: 4) == 4)
    }

    @Test func changesInsideAreHiddenAndCounted() {
        let diff = FileDiff(old: lines(10), new: lines(10, [3: "new", 6: "new"]), hunks: [Hunk(old: 3..<4, new: 3..<4), Hunk(old: 6..<7, new: 6..<7)])
        let all = diff.unifiedRows(expanded: nil)
        let shown = CollapsedRows(all, of: diff, hiding: [2..<5])
        #expect(shown.rows == [.context(old: 0, new: 0), .context(old: 1, new: 1), .context(old: 5, new: 5), .removed(old: 6), .added(new: 6)]
            + (7..<10).map { .context(old: $0, new: $0) })
        #expect(shown.blocks[1]?.hasChanges == true)
        // What was removed right below the block belongs to what follows.
        let below = CollapsedRows(all, of: diff, hiding: [4..<6])
        #expect(below.rows.contains(.removed(old: 6)) && below.blocks.values.first?.hasChanges == false)
    }

    @Test func aFoldThatReachesFurtherStays() {
        let diff = FileDiff(old: lines(60), new: lines(60, [2: "new"]), hunks: [Hunk(old: 2..<3, new: 2..<3)])
        let all = diff.unifiedRows(expanded: [])
        guard case .fold(let id, let count)? = all.last else { Issue.record("No fold"); return }
        #expect(CollapsedRows(all, of: diff, hiding: [1..<(id + 3)]).rows.last == .fold(id: id, count: count))
        #expect(CollapsedRows(all, of: diff, hiding: [1..<60]).rows == [.context(old: 0, new: 0)])
    }
}
