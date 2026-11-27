import Foundation
import MediaCore

/// MediaCore models saved as JSON in `Fixtures/canonical`: what every backend must map its own
/// recorded responses to. Backend tests compare their mapping against these; tests of modules
/// above the backends (LibraryStore, PlaybackKit) load them and never see a server's JSON.
public enum CanonicalFixtures {
    public static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // MediaCoreTestSupport
        .deletingLastPathComponent()  // Sources
        .deletingLastPathComponent()  // MediaCore
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("Fixtures/canonical")

    /// Stable output, so a changed mapping shows up as a readable diff.
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func load<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try decoder.decode(T.self, from: Data(contentsOf: directory.appendingPathComponent("\(name).json")))
    }

    public static func save<T: Encodable>(_ value: T, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data = try encoder.encode(value)
        data.append(contentsOf: Array("\n".utf8))
        try data.write(to: directory.appendingPathComponent("\(name).json"))
    }

    /// `RECORD_CANONICAL=1` rewrites the canonical files from the current mapping. Review the diff.
    public static var recording: Bool { ProcessInfo.processInfo.environment["RECORD_CANONICAL"] == "1" }
}
