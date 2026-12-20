import Foundation
import Testing
@testable import VibeDiffCore

@Suite(.serialized) struct CodeLinkTests {
    /// Where the name marked with `|` in front of it leads, as `file:line`; `file` alone for a whole file.
    private func target(_ path: String, _ marked: String, _ files: [String: String] = [:], _ prepare: (TemporaryRepo) throws -> Void = { _ in }) async throws -> String? {
        let before = marked.prefix { $0 != "|" }
        let text = marked.replacingOccurrences(of: "|", with: "", range: marked.range(of: "|"))
        let repo = try TemporaryRepo()
        for (path, text) in files { try repo.write(path, text) }
        try repo.write(path, text)
        try prepare(repo)
        try repo.git("add", "-A")
        try repo.git("commit", "-m", "start")
        let tree = try #require(SyntaxTree(TextLines(text), language: Language(path: path)!))
        let lines = before.split(separator: "\n", omittingEmptySubsequences: false)
        guard let link = tree.link(line: lines.count - 1, utf16Offset: lines.last!.utf16.count) else { return nil }
        switch try await GitClient.open(repo.root).target(of: link, in: tree, path: path) {
        case .places(let places): return places.map { place in place.line.map { "\(place.path):\($0)" } ?? place.path }.sorted().joined(separator: " ")
        case .package(let name): return "package " + name
        case .nothing: return "nothing"
        }
    }

    private let button = ["src/ui/Button.tsx": "type Props = {};\n\nexport function Button(props: Props) { return null; }\nexport default Button;\n"]

    @Test(arguments: [
        "import { Button } from './ui/Button';\nconst a = <|Button />;\n",
        "import { Button } from './ui/Button';\nconst a = <Button></|Button>;\n",
        "import { |Button } from './ui/Button';\n",
        "import { Button as |Plain } from './ui/Button';\n",
        "import { Button as Plain } from './ui/Button';\nconst a = <|Plain />;\n",
        "import |Anything from './ui/Button';\n",
        "import Anything from './ui/Button';\nrender(|Anything);\n",
        "import * as ui from './ui/Button';\nconst a = <ui.|Button />;\n",
        "const { Button } = require('./ui/Button');\n|Button();\n",
        "const { Button: B } = await import('./ui/Button');\n|B();\n",
        "export { |Button } from './ui/Button';\n",
    ]) func aComponentLeadsToItsDefinition(code: String) async throws {
        #expect(try await target("src/app.tsx", code, button) == "src/ui/Button.tsx:3")
    }

    @Test(arguments: [
        "import { Button } from '|./ui/Button';\n", "import { Button } from './ui/But|ton';\n", "import './ui/|Button';\n", "export * from './ui/|Button';\n",
        "const Button = lazy(() => import('./ui/|Button'));\n", "import * as |ui from './ui/Button';\n", "jest.mock('./ui/|Button');\n",
        "import { |Missing } from './ui/Button';\n",
    ]) func aPathLeadsToTheFile(code: String) async throws {
        #expect(try await target("src/app.tsx", code, button) == "src/ui/Button.tsx")
    }

    @Test func filesThatPassANameOn() async throws {
        let files = button.merging([
            "src/ui/index.ts": "export * from './Icon';\nexport * from './Button';\nexport { default as Main, Button as Other } from './Button';\nexport * as all from './Button';\n",
            "src/ui/Icon.tsx": "export * from './index';\nexport const Icon = () => null, { size, color: [tint] } = theme;\n",
            "src/barrel.ts": "import { Icon } from './ui';\nimport Button from './ui/Button';\nexport { Icon as Glyph, Button };\nexport default Button;\n",
        ]) { $1 }
        func found(_ name: String, _ module: String) async throws -> String? { try await target("src/app.tsx", "import { \(name) as x } from '\(module)';\n|x;\n", files) }
        #expect(try await found("Button", "./ui") == "src/ui/Button.tsx:3")
        #expect(try await found("Main", "./ui") == "src/ui/Button.tsx:3")
        #expect(try await found("Other", "./ui") == "src/ui/Button.tsx:3")
        #expect(try await found("all", "./ui") == "src/ui/Button.tsx")
        #expect(try await found("tint", "./ui") == "src/ui/Icon.tsx:2")
        #expect(try await found("Glyph", "./barrel") == "src/ui/Icon.tsx:2")
        #expect(try await found("Button", "./barrel") == "src/ui/Button.tsx:3")
        #expect(try await found("default", "./barrel") == "src/ui/Button.tsx:3")
        #expect(try await found("Nobody", "./ui") == "src/ui/index.ts")
    }

    @Test(arguments: [
        ("const Card = () => null;\nexport default memo(forwardRef(Card));\n", "1"),
        ("const a = 1;\nexport default () => null;\n", "2"),
        ("\nexport default class Card {}\n", "2"),
        ("\n\nexport default { name: 'card' };\n", "3"),
        ("function Card() {}\nmodule.exports = Card;\n", "1"),
        ("const Card = 1;\nexport { Card as default };\n", "1"),
    ]) func defaultExports(code: String, line: String) async throws {
        #expect(try await target("app.js", "import Card from './card';\n|Card;\n", ["card.js": code]) == "card.js:\(line)")
    }

    @Test func namesOfTheSameFile() async throws {
        func line(_ code: String) async throws -> String? { try await target("a.tsx", code)?.replacingOccurrences(of: "a.tsx:", with: "") }
        #expect(try await line("const x = 1;\nfunction f(x: number) {\n  return () => |x;\n}\n") == "2")
        #expect(try await line("const x = 1;\nfunction f() {\n  if (a) { const x = 2; }\n  return |x;\n}\n") == "1")
        #expect(try await line("function f({ a, b: [c = 1], ...rest }) {\n  return |rest;\n}\n") == "1")
        #expect(try await line("interface Props { a: string }\nconst f = (p: |Props) => p;\n") == "1")
        #expect(try await line("for (const item of list) {\n  |item;\n}\n") == "1")
        #expect(try await line("try {} catch (error) {\n  |error;\n}\n") == "1")
        #expect(try await line("function f<T>(a: T) {\n  let b: |T;\n}\n") == "1")
        #expect(try await line("const later = () => |used();\n\nfunction used() {}\n") == "3")
        #expect(try await line("const total = 1;\nconst sum = { |total };\n") == "1")
        #expect(try await line("enum Color {\n  Red,\n  Blue = 2,\n}\nColor.|Blue;\n") == "3")
        #expect(try await line("const api = {\n  get() {},\n  put: () => 1,\n} as const;\napi.|put();\n") == "3")
        #expect(try await line("class Cart {\n  items = [];\n  add() {}\n  fill() { this.|add(); }\n}\n") == "3")
        #expect(try await line("const Item = () => null;\nconst Menu = () => null;\nMenu.Item = Item;\nconst a = <Menu.|Item />;\n") == "1")
    }

    @Test(arguments: ["const a = <|div />;\n", "|console.log(1);\n", "console.|log(1);\n", "const a = '|./card';\n", "// |Card\nconst Card = 1;\n", "|return;\n", "f({ |key: 1 });\n"])
    func whatLeadsNowhere(code: String) async throws {
        #expect(try await target("a.tsx", code) == nil)
    }

    @Test func membersOfOtherFiles() async throws {
        let files = [
            "api.ts": "export const api = {\n  load() {},\n};\nexport class Cart {\n  static make() {}\n  pay() {}\n}\n",
            "other.ts": "class Bill {\n  pay() {}\n}\n",
            "page.module.scss": ".header-top {}\n.page {\n  .header { color: red; }\n}\n",
        ]
        #expect(try await target("a.ts", "import { api } from './api';\napi.|load();\n", files) == "api.ts:2")
        #expect(try await target("a.ts", "import { Cart } from './api';\nCart.|make();\n", files) == "api.ts:5")
        // What it is an instance of is not known, so every class counts.
        #expect(try await target("a.ts", "import { open } from './api';\nopen().|pay();\n", files) == "api.ts:6 other.ts:2")
        #expect(try await target("a.ts", "open().|never();\n", files) == "nothing")
        #expect(try await target("a.ts", "import styles from './page.module.scss';\nstyles.|header;\n", files) == "page.module.scss:3")
        #expect(try await target("a.ts", "import |styles from './page.module.scss';\n", files) == "page.module.scss")
    }

    @Test func pathsOfATypeScriptProject() async throws {
        let files = [
            "web/tsconfig.json": "{\n  // the app\n  \"extends\": \"../base\",\n  \"references\": [{ \"path\": \"./tsconfig.app.json\" }],\n}\n",
            "web/tsconfig.app.json": "{ \"compilerOptions\": { \"paths\": { \"@/*\": [\"./missing/*\", \"./src/*\"], \"config\": [\"./settings.ts\"] } } }\n",
            "base.json": "{ \"compilerOptions\": { \"baseUrl\": \"./shared\", /* all */ } }\n",
            "web/src/ui/index.tsx": "export const Button = 1;\n", "web/settings.ts": "export const a = 1;\n", "shared/format.ts": "export const b = 1;\n",
            "other/src/ui/index.tsx": "export const Button = 2;\n",
        ]
        func found(_ module: String) async throws -> String? { try await target("web/src/pages/a.ts", "import '|\(module)';\n", files) }
        #expect(try await found("@/ui") == "web/src/ui/index.tsx")
        #expect(try await found("config") == "web/settings.ts")
        #expect(try await found("format") == "shared/format.ts")
        #expect(try await found("@/nothing") == "nothing")
    }

    @Test func anAliasThatOnlyTheBundlerKnows() async throws {
        let files = ["web/src/ui/Card.tsx": "export const Card = 1;\n", "admin/src/ui/Card.tsx": "export const Card = 1;\n", "web/src/[id]/page.tsx": "", "web/client.ts": ""]
        func found(_ module: String) async throws -> String? { try await target("admin/src/a.ts", "import '|\(module)';\n", files) }
        #expect(try await found("@/ui/Card") == "admin/src/ui/Card.tsx")
        #expect(try await found("@ui/Card") == "admin/src/ui/Card.tsx")
        #expect(try await found("src/ui/Card") == "admin/src/ui/Card.tsx")
        #expect(try await found("~/[id]/page") == "web/src/[id]/page.tsx")
        // Not installed, and no alias.
        #expect(try await found("react-dom/client") == "nothing")
    }

    @Test func packages() async throws {
        func found(_ module: String) async throws -> String? {
            try await target("app/a.ts", "import { Button } from '\(module)';\n|Button;\n", [
                ".gitignore": "node_modules\n", "packages/ui/src/index.ts": "export * from './button';\n", "packages/ui/src/button.tsx": "\nexport const Button = 1;\n",
                "packages/ui/package.json": "{ \"exports\": { \".\": { \"types\": \"./dist/index.d.ts\" }, \"./parts/*\": \"./src/*.tsx\" } }",
                "node_modules/react/index.js": "", "node_modules/react/package.json": "{}",
            ]) { repo in
                let modules = repo.root.appendingPathComponent("app/node_modules/@shop")
                try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(atPath: modules.path + "/ui", withDestinationPath: "../../../packages/ui")
            }
        }
        #expect(try await found("@shop/ui") == "packages/ui/src/button.tsx:2")
        #expect(try await found("@shop/ui/parts/button") == "packages/ui/src/button.tsx:2")
        #expect(try await found("react") == "package react")
        #expect(try await found("node:fs") == "package node:fs")
    }

    @Test func endingsAndBorders() async throws {
        let files = ["b.ts": "", "c/index.js": "", "icon.svg": "<svg/>", "d.json": "{}"]
        func found(_ module: String) async throws -> String? { try await target("src/a.ts", "import '|\(module)';\n", files) }
        #expect(try await found("../b.js") == "b.ts")
        #expect(try await found("../c") == "c/index.js")
        #expect(try await found("../c/") == "c/index.js")
        #expect(try await found("../C/Index") == (FileManager.default.fileExists(atPath: "/ETC") ? "c/index.js" : "nothing"))
        #expect(try await found("../icon.svg?react") == "icon.svg")
        #expect(try await found("../d.json") == "d.json")
        #expect(try await found("../../../../../../../../../../etc/hosts") == "nothing")
    }

    @Test func membersOfObjectsInOtherFiles() async throws {
        let files = [
            "lib/shop.ts": "import { cartApi } from './cart-api';\nimport orders from './orders';\nexport const shop = {\n  cart: cartApi,\n  orders,\n  nested: { deep: { pay: () => 1 } },\n};\n",
            "lib/cart-api.ts": "export const cartApi = {\n  add: () => 1,\n  remove() {},\n};\n",
            "lib/orders.ts": "const orders = {\n  list: async () => [],\n};\nexport default orders;\n",
        ]
        func found(_ code: String) async throws -> String? { try await target("src/page.ts", "import { shop } from '../lib/shop';\nimport * as all from '../lib/shop';\n\(code);\n", files) }
        #expect(try await found("shop.|cart.add()") == "lib/cart-api.ts:1")
        #expect(try await found("shop.cart.|add()") == "lib/cart-api.ts:2")
        #expect(try await found("shop.cart.|remove()") == "lib/cart-api.ts:3")
        #expect(try await found("shop.orders.|list()") == "lib/orders.ts:2")
        #expect(try await found("shop.nested.deep.|pay()") == "lib/shop.ts:6")
        #expect(try await found("all.shop.cart.|add()") == "lib/cart-api.ts:2")
        #expect(try await found("useQuery(shop.cart.|add)") == "lib/cart-api.ts:2")
        // What the owner is cannot be told, so the name alone has to do.
        #expect(try await found("client().cart.|add()") == "lib/cart-api.ts:2")
        #expect(try await found("shop.cart.|missing()") == "nothing")
    }

    @Test func environmentVariables() async throws {
        func found(_ code: String) async throws -> String? {
            try await target("web/src/a.ts", code, [:]) { repo in
                try repo.write(".gitignore", ".env*\n!.env.example\n")
                try repo.write(".env", "A=1\n  export  API_URL = 2\nAPI_URL_OLD=3\n#API_URL=4\n")
                try repo.write("web/.env.local", "API_URL=5\n")
                try repo.write("web/.env.example", "API_URL=\nONLY_HERE=\n")
                try repo.write("other/.env", "API_URL=6\n")
            }
        }
        // The nearest first, and examples last.
        for code in ["f(process.env.|API_URL);\n", "f(process.env['|API_URL']);\n", "const { |API_URL } = process.env;\n", "const { |API_URL: url = 'x' } = process.env;\n", "f(import.meta.env.|API_URL);\n"] {
            #expect(try await found(code) == ".env:2 web/.env.example:1 web/.env.local:1", "\(code)")
        }
        #expect(try await found("f(process.env.|ONLY_HERE);\n") == "web/.env.example:2")
        #expect(try await found("f(process.env.|NODE_ENV);\n") == "")
        #expect(try await found("const env = { A: 1 };\nf(env.|A);\n") == "web/src/a.ts:1")
    }

    @Test func theRangeOfALink() throws {
        let tree = try #require(SyntaxTree(TextLines("const \u{1F600}a = 'é';\nimport { é, Card } from './ü/card';\nfunction f() {}\n"), language: .tsx))
        let name = try #require(tree.link(line: 1, utf16Offset: 14))
        #expect(name.range == 12..<16 && name.name == "Card" && !name.isDefinition)
        let path = try #require(tree.link(line: 1, utf16Offset: 30))
        #expect(path.range == 24..<34 && path.name == "./ü/card")
        #expect(tree.link(line: 2, utf16Offset: 9)?.isDefinition == true)
        #expect(tree.link(line: 2, utf16Offset: 400) == nil && tree.link(line: 9, utf16Offset: 0) == nil)
    }
}
