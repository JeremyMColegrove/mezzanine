// swift-tools-version:6.0
import PackageDescription

// DesignSystem depends on nothing: it must stay free of Plex, player and storage types.
let package = Package(
    name: "DesignSystem",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
    ],
    targets: [
        .target(name: "DesignSystem", resources: [.process("Resources")]),
        .testTarget(name: "DesignSystemTests", dependencies: ["DesignSystem"]),
    ]
)
