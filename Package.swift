// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VibeDiff",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        .target(name: "VibeDiffCore"),
        .executableTarget(
            name: "VibeDiff",
            dependencies: [
                "VibeDiffCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "VibeDiffCoreTests", dependencies: ["VibeDiffCore"]),
        .testTarget(
            name: "VibeDiffTests",
            dependencies: ["VibeDiff", "VibeDiffCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
