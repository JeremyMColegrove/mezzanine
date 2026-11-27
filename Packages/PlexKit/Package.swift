// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PlexKit",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "PlexKit", targets: ["PlexKit"]),
    ],
    targets: [
        .target(name: "PlexKit"),
        .testTarget(name: "PlexKitTests", dependencies: ["PlexKit"]),
    ]
)
