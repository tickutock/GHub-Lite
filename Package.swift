// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GHubLite",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "GHubCore"),
        .executableTarget(name: "GHubLite", dependencies: ["GHubCore"]),
        .executableTarget(name: "GHubLiteProbe", dependencies: ["GHubCore"]),
        .testTarget(name: "GHubCoreTests", dependencies: ["GHubCore"]),
    ]
)
