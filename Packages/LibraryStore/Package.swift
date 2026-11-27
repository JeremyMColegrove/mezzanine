// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LibraryStore",
    platforms: [.macOS(.v15), .tvOS(.v18), .iOS(.v18)],
    products: [
        .library(name: "LibraryStore", targets: ["LibraryStore"]),
    ],
    dependencies: [
        .package(path: "../MediaCore"),
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0"),
    ],
    targets: [
        .target(
            name: "LibraryStore",
            dependencies: ["MediaCore", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "LibraryStoreTests",
            dependencies: [
                "LibraryStore", "MediaCore",
                .product(name: "MediaCoreTestSupport", package: "MediaCore"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
    ]
)
