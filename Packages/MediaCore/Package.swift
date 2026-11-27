// swift-tools-version:6.0
import PackageDescription

// MediaCore is the app's own vocabulary: models, errors and the backend protocols. It depends on
// nothing and knows no server API. Backends (PlexKit, later JellyfinKit) map their wire formats
// into these types; every other module uses only these types.
let package = Package(
    name: "MediaCore",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "MediaCore", targets: ["MediaCore"]),
        // For test targets only: loads the canonical model fixtures in Fixtures/canonical.
        .library(name: "MediaCoreTestSupport", targets: ["MediaCoreTestSupport"]),
    ],
    targets: [
        .target(name: "MediaCore"),
        .target(name: "MediaCoreTestSupport", dependencies: ["MediaCore"]),
        .testTarget(name: "MediaCoreTests", dependencies: ["MediaCore", "MediaCoreTestSupport"]),
    ]
)
