// swift-tools-version:6.0
import PackageDescription

// PlaybackPlanner decides how one file plays on one device: which engine, what happens to Dolby
// Vision and HDR, whether audio is passed through or decoded, how subtitles are drawn, and what the
// TV should switch to. It is a pure function of value types: no AVFoundation, VideoToolbox, libmpv
// or FFmpeg (scripts/lint-boundaries.sh enforces this). See docs/playback-architecture.md.
let package = Package(
    name: "PlaybackPlanner",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "PlaybackPlanner", targets: ["PlaybackPlanner"]),
    ],
    dependencies: [
        .package(path: "../MediaCore"),
    ],
    targets: [
        .target(name: "PlaybackPlanner", dependencies: ["MediaCore"]),
        .testTarget(
            name: "PlaybackPlannerTests",
            dependencies: ["PlaybackPlanner", "MediaCore", .product(name: "MediaCoreTestSupport", package: "MediaCore")],
            exclude: ["Golden"]
        ),
    ]
)
