// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PlaybackKit",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "PlaybackKit", targets: ["PlaybackKit"]),
    ],
    dependencies: [
        .package(path: "../MediaCore"),
        .package(path: "../PlaybackPlanner"),
        // LGPL build of libmpv + FFmpeg. Do NOT switch to the "MPVKit-GPL" product (see docs/licenses.md).
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.0-n9.0.2"),
    ],
    targets: [
        .target(
            name: "PlaybackKit",
            dependencies: [
                "MediaCore",
                "PlaybackPlanner",
                .product(name: "MPVKit", package: "MPVKit"),
            ],
            // MPVKit's static libraries (libmpv, libass, libplacebo, MoltenVK) use these system
            // frameworks, but its manifest does not link them for iOS/tvOS. Linking is not importing:
            // no PlaybackKit source imports UIKit.
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("IOSurface"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("UIKit", .when(platforms: [.iOS, .tvOS])),
                .linkedFramework("OpenGLES", .when(platforms: [.iOS, .tvOS])),
            ]
        ),
        .testTarget(
            name: "PlaybackKitTests",
            dependencies: ["PlaybackKit", "MediaCore", "PlaybackPlanner", .product(name: "MediaCoreTestSupport", package: "MediaCore")]
        ),
    ]
)
