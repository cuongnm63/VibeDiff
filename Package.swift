// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VibeDiff",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "VibeDiffCore"),
        .testTarget(name: "VibeDiffCoreTests", dependencies: ["VibeDiffCore"]),
    ]
)
