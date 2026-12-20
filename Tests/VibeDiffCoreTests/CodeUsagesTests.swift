import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) struct CodeUsagesTests {
    /// Who uses the definitions of `path`, as `name: file:line caller`.
    private func usages(of path: String, in files: [String: String], _ prepare: (TemporaryRepo) throws -> Void = { _ in }) async throws -> [String: [String]] {
        let repo = try TemporaryRepo()
        for (path, text) in files { try repo.write(path, text) }
        try repo.git("add", "-A")
        try repo.git("commit", "-m", "start")
        try prepare(repo)
        let client = try await GitClient.open(repo.root)
        let tree = try #require(SyntaxTree(TextLines(files[path]!), language: Language(path: path)!))
        let definitions = tree.outline.definitions
        let found = try await client.usages(of: definitions, in: tree, path: path)
        #expect(found.allSatisfy { $0.count == $0.shown.count && !$0.isCut })
        var named: [String: [String]] = [:]
        for (definition, usages) in zip(definitions, found) {
            named[definition.name] = usages.shown.map { "\($0.path):\($0.line) \($0.caller ?? "-")" }
        }
        return named
    }

    @Test func callsInTheSameFile() async throws {
        let found = try await usages(of: "a.ts", in: ["a.ts": """
        // total in a comment
        export function total(total2: number) { return "total"; }
        const x = { total, total: 1 };
        function pay() {
          const inner = () => total(1);
          return inner();
        }
        function other() { const inner = 1; return inner; }
        export { total };
        export default total;
        """])
        #expect(found["total"] == ["a.ts:3 -", "a.ts:5 inner"])
        #expect(found["inner"] == ["a.ts:6 pay"])
        #expect(found["pay"] == [])
    }

    @Test func callsInFilesThatImportIt() async throws {
        let found = try await usages(of: "src/cart.ts", in: [
            "src/cart.ts": "export function total() {}\nexport class Cart {\n  add() {}\n}\nexport interface Line { a: string }\n",
            "src/pay.ts": "import { total as sum, type Line } from './cart';\nexport const pay = (line: Line) => {\n  return sum();\n};\n",
            "src/all.ts": "import * as cart from './cart';\nclass Page {\n  open() { cart.total(); new cart.Cart().add(); }\n}\n",
            "src/index.ts": "export * from './cart';\n",
            "app/view.tsx": "import { Cart, total } from '../src';\nfunction View() { const c = new Cart(); c.add(); return <p>{total()}</p>; }\n",
            "app/alias.js": "const { total } = require('@/src/cart');\ntotal();\n",
            // Its own, and one that comes from another file.
            "src/own.ts": "function total() {}\ntotal();\n",
            "src/tax.ts": "export const total = () => 1;\n",
            "src/bill.ts": "import { total } from './tax';\ntotal();\n",
            "notes.md": "total()\n",
        ])
        #expect(found["total"] == ["app/alias.js:2 -", "app/view.tsx:2 View", "src/all.ts:3 open", "src/pay.ts:3 pay"])
        #expect(found["Cart"] == ["app/view.tsx:2 View", "src/all.ts:3 open"])
        #expect(found["add"] == ["app/view.tsx:2 View", "src/all.ts:3 open"])
        #expect(found["Line"] == ["src/pay.ts:2 pay"])
    }

    @Test func componentsCountOncePerElement() async throws {
        let found = try await usages(of: "Card.tsx", in: [
            "Card.tsx": "export default function Card({ a }) {\n  return null;\n}\n",
            "Page.tsx": "import Card from './Card';\nexport const Page = () => (\n  <Card a={1}><b /></Card>\n);\nexport const Other = () => <Card />;\n",
        ])
        #expect(found["Card"] == ["Page.tsx:3 Page", "Page.tsx:5 Other"])
    }

    @Test func installedPackagesAndIgnoredFilesDoNotCount() async throws {
        let found = try await usages(of: "src/debounce.ts", in: [
            ".gitignore": "node_modules\ndist\n",
            "src/debounce.ts": "export function debounce() {}\n",
            "a.ts": "import { debounce } from 'lodash';\ndebounce();\n",
            "b.ts": "import { debounce } from '@acme/tools';\ndebounce();\n",
        ]) { repo in
            try repo.write("node_modules/lodash/index.js", "debounce();\n")
            try repo.write("dist/a.js", "import { debounce } from '../src/debounce';\ndebounce();\n")
            // New, so git does not know it yet.
            try repo.write("new.ts", "import { debounce } from './src/debounce';\ndebounce();\n")
            // A workspace package is a link to a folder of the project.
            try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("node_modules/@acme"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: repo.root.appendingPathComponent("node_modules/@acme/tools"), withDestinationURL: repo.root.appendingPathComponent("src"))
        }
        #expect(found["debounce"] == ["b.ts:2 -", "new.ts:2 -"])
    }

    @Test func functionsInAnObject() async throws {
        let found = try await usages(of: "apis/coffee.ts", in: [
            "apis/coffee.ts": "export const coffeeApi = {\n  getPrices: (pod?: string) =>\n    request.get(pod),\n  getCups() {},\n  getNone: () => 1,\n};\n",
            "apis/index.ts": "import { coffeeApi } from './coffee';\nexport const api = { coffee: coffeeApi };\n",
            "a.ts": "import { coffeeApi } from './apis/coffee';\nexport const load = () => coffeeApi.getPrices('a');\nuseQuery({ queryFn: coffeeApi.getCups });\n",
            "b.ts": "import { api } from './apis';\nfunction page() { return api.coffee?.getPrices(); }\nconst { getCups } = api.coffee;\n",
        ])
        #expect(found["getPrices"] == ["a.ts:2 load", "b.ts:2 page"] && found["getCups"] == ["a.ts:3 -", "b.ts:3 -"] && found["getNone"] == [])
    }

    private func unused(_ path: String, _ files: [String: String]) async throws -> [String] {
        let repo = try TemporaryRepo()
        for (path, text) in files { try repo.write(path, text) }
        try repo.git("add", "-A")
        try repo.git("commit", "-m", "start")
        let tree = try #require(SyntaxTree(TextLines(files[path]!), language: Language(path: path)!)), definitions = tree.outline.definitions
        let found = try await GitClient.open(repo.root).usages(of: definitions, in: tree, path: path)
        return zip(definitions, found).filter { $1.isUnused }.map(\.0.name)
    }

    @Test func constantsAreUsedToo() async throws {
        let files = [
            "src/limits.ts": "export const MAX = 5;\nexport const sizes = ['s', 'm'];\nexport const LEFT = 1;\nconst own = 2;\nconst none = 3;\nexport const twice = own * 2;\n",
            "src/cart.ts": "import { MAX, sizes } from './limits';\nif (a > MAX) sizes.map(b);\nsizes.length;\n",
            "src/other.ts": "const MAX = 1;\nlog(MAX);\n",
        ]
        let found = try await usages(of: "src/limits.ts", in: files)
        #expect(found["MAX"] == ["src/cart.ts:2 -"] && found["sizes"] == ["src/cart.ts:2 -", "src/cart.ts:3 -"] && found["own"] == ["src/limits.ts:6 -"])
        #expect(try await unused("src/limits.ts", files) == ["LEFT", "none", "twice"])
    }

    @Test func functionsInAnObjectThatNobodyCalls() async throws {
        let api = "export const api = {\n  load: () => 1,\n  save() {},\n};\n"
        #expect(try await unused("api.ts", ["api.ts": api, "all.ts": "import { api } from './api';\nexport const all = { api };\nall.api.load();\n"]) == ["save"])
        // Whoever gets all of it may call any of them.
        for use in ["run(api);", "new Client({ api });", "const { ...rest } = api;", "for (const key in api) api[key]();", "const view = <View api={api} />;"] {
            #expect(try await unused("api.ts", ["api.ts": api, "all.tsx": "import { api } from './api';\n\(use)\n"]) == [], "\(use)")
        }
        #expect(try await unused("own.ts", ["own.ts": "const options = {\n  retry: () => 1,\n};\nstart(options);\nconst left = {\n  gone: () => 1,\n};\n"]) == ["left", "gone"])
    }

    @Test func whatMayBeUsedIsNotCalledUnused() async throws {
        let cart = "export function total() {}\nexport function tax() {}\nexport function sum() {}\nexport function left() {}\nexport default function Cart() {}\n"
        // Under another name, as a member of something, and by a tool.
        #expect(try await unused("cart.js", ["cart.js": cart, "a.js": "const cart = require('./cart');\ncart.total();\n", "b.js": "export { tax as vat } from './cart';\n",
                                             "c.js": "lazy(() => import('./cart').then((m) => m.sum));\n"]) == ["left"])
        // Imported or passed on from this file, not from another one that has the same name.
        #expect(try await unused("cart.js", ["cart.js": cart, "a.js": "import { total } from './cart';\nimport { left } from './tax';\n", "b.js": "export { sum } from './cart';\n",
                                             "tax.js": "export const left = 1;\n"]) == ["tax", "left"])
        #expect(try await unused("next.config.js", ["next.config.js": "export const rewrites = () => [];\n"]) == [])
        #expect(try await unused("a.d.ts", ["a.d.ts": "interface A { b: string }\n"]) == [])
    }

    @Test func aPopularNameIsCountedButNotListedWhole() async throws {
        let repo = try TemporaryRepo()
        let text = "function a() {}\n" + String(repeating: "a();\n", count: 900)
        try repo.write("a.js", text)
        try repo.git("add", "-A")
        try repo.git("commit", "-m", "start")
        let tree = try #require(SyntaxTree(TextLines(text), language: .javascript))
        let found = try await GitClient.open(repo.root).usages(of: tree.outline.definitions, in: tree, path: "a.js")
        #expect(found[0].count == 900 && found[0].shown.count == CodeUsages.shownLimit)
    }
}
