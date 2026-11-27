import Foundation

/// Locates generated test media. Run `scripts/make-fixtures.sh` first.
enum Fixtures {
    static let mediaDirectory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()      // PlaybackKitTests
        .deletingLastPathComponent()      // Tests
        .deletingLastPathComponent()      // PlaybackKit
        .deletingLastPathComponent()      // Packages
        .deletingLastPathComponent()      // repo root
        .appendingPathComponent("Fixtures/media", isDirectory: true)

    static func media(_ name: String) -> URL { mediaDirectory.appendingPathComponent(name) }

    static func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: media(name).path) }
}
