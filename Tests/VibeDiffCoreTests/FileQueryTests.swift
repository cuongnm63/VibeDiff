import Foundation
import Testing
@testable import VibeDiffCore

struct FileQueryTests {
    private static let tree = FileTree(Data([
        "src/cart.ts", "src/cart-total.ts", "src/shopping-cart.ts", "cart/index.ts", "test/cart.test.ts", "docs/Über uns.md", "docs/đơn hàng.md", "README.md",
    ].flatMap { Array($0.utf8) + [0] }))

    private func find(_ text: String, limit: Int = 50) async throws -> [String] {
        await Self.tree.files(matching: try #require(FileQuery(text)), limit: limit)
    }

    @Test func namesThatBeginWithItComeFirstAndFoldersLast() async throws {
        #expect(try await find("cart") == ["src/cart.ts", "test/cart.test.ts", "src/cart-total.ts", "src/shopping-cart.ts", "cart/index.ts"])
        #expect(try await find("cart", limit: 2).count == 2)
    }

    @Test func everyWordMustBeThereAndLettersMayBeScattered() async throws {
        #expect(try await find("test cart") == ["test/cart.test.ts"])
        #expect(try await find("src/cart") == ["src/cart.ts", "src/cart-total.ts"])
        #expect(try await find("crtst") == ["test/cart.test.ts"])
        #expect(try await find("nothing-like-it") == [])
    }

    @Test func foldersAreFoundByTheirOwnNames() async throws {
        let tree = FileTree(Data(["Src/Cart/items/a.ts", "Src/Cart/b.ts", "Src/cart.ts", "Đơn/cart/c.ts", ".idea/cart/d.xml"].flatMap { Array($0.utf8) + [0] }))
        func find(_ text: String) async throws -> [String] { await tree.files(matching: try #require(FileQuery(text)), folders: true, limit: 50) }
        // Not `items`, which is only in one, but the files in it as before.
        #expect(try await find("cart").filter { $0.hasSuffix("/") } == ["Src/Cart/", "Đơn/cart/"])
        #expect(try await find("cart").first == "Src/Cart/")
        #expect(try await find("src/cart").contains("Src/Cart/"))
        #expect(try await find("cart/").prefix(2) == ["Src/Cart/", "Đơn/cart/"])
        #expect(try await find("src itm") == ["Src/Cart/items/"])
        #expect(try await find("don") == ["Đơn/", "Đơn/cart/c.ts"])
        #expect(try await find("cart:3").allSatisfy { !$0.hasSuffix("/") })
    }

    @Test func caseAndAccentsDoNotCount() async throws {
        #expect(try await find("readme") == ["README.md"])
        #expect(try await find("UBER") == ["docs/Über uns.md"])
        #expect(try await find("don hang") == ["docs/đơn hàng.md"])
        #expect(try await find("Đơn") == ["docs/đơn hàng.md"])
    }

    @Test func aNumberAfterAColonIsALine() throws {
        #expect(try #require(FileQuery("cart.ts:42")).line == 42)
        #expect(try #require(FileQuery("cart.ts:")).line == nil)
        #expect(try #require(FileQuery("cart.ts:42:7")).line == 42)
        #expect(FileQuery("  ") == nil && FileQuery(":12") == nil)
    }

    @Test func pastedPlacesAreFound() async throws {
        for text in ["./src/cart.ts", "src/cart.ts:", "src/cart.ts:42", "src/cart.ts:42:7"] { #expect(try await find(text) == ["src/cart.ts"]) }
    }

    @Test func marksWhatWasFound() throws {
        let marks = try #require(FileQuery("cart src")).marks(name: "cart.ts", folder: "src")
        #expect(marks.titleRanges == [NSRange(location: 0, length: 4)] && marks.detailRanges == [NSRange(location: 0, length: 3)])
        #expect(try #require(FileQuery("cts")).marks(name: "cart.ts", folder: "").titleRanges.map(\.location) == [0, 3, 6])
    }

    @Test func aLargeProjectIsSearchedQuickly() async throws {
        let paths = (0..<100_000).map { "packages/package-\($0 % 1_000)/src/component-\($0).ts" }
        let tree = FileTree(Data(paths.flatMap { Array($0.utf8) + [0] }))
        let start = ContinuousClock.now
        #expect(await tree.files(matching: try #require(FileQuery("comp 4242")), limit: 100).contains("packages/package-242/src/component-4242.ts"))
        // Debug builds are about 20 times slower than the app.
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
