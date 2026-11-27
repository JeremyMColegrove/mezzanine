// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AppCore",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
    ],
    dependencies: [
        .package(path: "../PlexKit"),
        .package(path: "../LibraryStore"),
        .package(path: "../PlaybackKit"),
        .package(path: "../DesignSystem"),
    ],
    targets: [
        .target(name: "AppCore", dependencies: ["PlexKit", "LibraryStore", "PlaybackKit", "DesignSystem"]),
        .testTarget(name: "AppCoreTests", dependencies: ["AppCore"]),
    ]
)
