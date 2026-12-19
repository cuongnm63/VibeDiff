import Foundation
import Testing
@testable import VibeDiffCore

struct FilterMatchTests {
    private let rows = [(title: "tea-house", detail: "~/Work/coffee"), (title: "coffee-shop", detail: "~/Work"),
                        (title: "Dự án Đà Lạt".decomposedStringWithCanonicalMapping, detail: "~/Cá nhân")]

    private func found(_ text: String) -> [Int] { FilterMatch.filter(rows, by: text).map(\.index) }

    @Test func nothingTypedKeepsEveryRowInOrder() {
        #expect(found("") == [0, 1, 2] && found("  ") == [0, 1, 2])
    }

    @Test func matchesInTheTitleComeFirst() {
        #expect(found("COFFEE") == [1, 0])
    }

    @Test func everyWordMustOccurSomewhere() {
        #expect(found("shop cof") == [1])
        #expect(found("house coffee") == [0])
        #expect(found("shop house") == [])
    }

    @Test func accentsDoNotCount() {
        #expect(found("du an da lat") == [2])
        #expect(found("Đà") == [2])
        #expect(found("ca nhan") == [2])
    }

    @Test func rangesFitTheShownText() throws {
        let match = try #require(FilterMatch.filter([(title: "Đồ án web", detail: "~/x/web")], by: "web").first)
        #expect(("Đồ án web" as NSString).substring(with: try #require(match.titleRanges.first)) == "web")
        #expect(match.detailRanges.isEmpty)
    }
}
