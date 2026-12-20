// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VibeDiff",
    platforms: [.macOS("14.4")],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        .target(
            name: "CTreeSitter",
            exclude: ["VERSIONS.md"],
            sources: [
                "lib.c",
                "grammars/javascript/src/parser.c", "grammars/javascript/src/scanner.c",
                "grammars/typescript/src/parser.c", "grammars/typescript/src/scanner.c",
                "grammars/tsx/src/parser.c", "grammars/tsx/src/scanner.c",
                "grammars/json/src/parser.c",
                "grammars/css/src/parser.c", "grammars/css/src/scanner.c",
                "grammars/scss/src/parser.c", "grammars/scss/src/scanner.c",
            ],
            cSettings: [
                .headerSearchPath("."),
                // common/scanner.h includes tree_sitter/parser.h without a relative path
                .headerSearchPath("grammars/typescript/src"),
                // Third-party sources, pinned and not edited; their warnings are not ours to fix.
                .unsafeFlags(["-w"]),
            ]
        ),
        // The warning is for `#embed` before C23.
        .target(name: "CFileIcons", exclude: ["VERSIONS.md", "icons.bin"], cSettings: [.unsafeFlags(["-w"])]),
        .target(
            name: "VibeDiffCore",
            dependencies: ["CTreeSitter", "CFileIcons"],
            resources: [
                .embedInCode("Queries/javascript.scm"), .embedInCode("Queries/jsx.scm"),
                .embedInCode("Queries/typescript.scm"), .embedInCode("Queries/css.scm"),
                .embedInCode("Queries/scss.scm"), .embedInCode("Queries/json.scm"),
            ]
        ),
        .executableTarget(
            name: "VibeDiff",
            dependencies: [
                "VibeDiffCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .target(
            name: "VibeDiffTestSupport",
            dependencies: ["VibeDiffCore"],
            path: "Tests/VibeDiffTestSupport"
        ),
        .testTarget(name: "VibeDiffCoreTests", dependencies: ["VibeDiffCore", "VibeDiffTestSupport"]),
        .testTarget(
            name: "VibeDiffTests",
            dependencies: ["VibeDiff", "VibeDiffCore", "VibeDiffTestSupport"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
