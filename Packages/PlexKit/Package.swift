// swift-tools-version:6.0
import PackageDescription

// The Plex backend: maps Plex's API into MediaCore's models. The only module that knows Plex.
let package = Package(
    name: "PlexKit",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "PlexKit", targets: ["PlexKit"]),
    ],
    dependencies: [
        .package(path: "../MediaCore"),
    ],
    targets: [
        .target(name: "PlexKit", dependencies: ["MediaCore"]),
        .testTarget(name: "PlexKitTests", dependencies: [
            "PlexKit",
            .product(name: "MediaCoreTestSupport", package: "MediaCore"),
        ]),
    ]
)
