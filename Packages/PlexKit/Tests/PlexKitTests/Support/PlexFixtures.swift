import Foundation
import MediaCore
@testable import PlexKit

/// Recorded, scrubbed Plex responses in /Fixtures/plex.
enum PlexFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Support
        .deletingLastPathComponent()  // PlexKitTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // PlexKit
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("Fixtures/plex")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(path))
    }

    static func reply(_ path: String, status: Int = 200) -> StubURLProtocol.Reply {
        // Missing fixtures fail the test through an empty body, which cannot decode.
        .json(status: status, body: (try? data(path)) ?? Data())
    }

    static let client = ClientInfo(
        version: "1.2.3", clientIdentifier: "test-client-id", platform: "macOS",
        platformVersion: "15.0", device: "Mac", deviceName: "Test Mac"
    )

    /// A minimal user body for flow tests. Not a recorded fixture: `user.json` is recorded by
    /// the integration tests with RECORD=1, and gets its own decoding test then.
    static let userBody = Data(#"{"id":1,"uuid":"abc","username":"tester","title":"Tester"}"#.utf8)

    static func pinBody(id: Int = 7, code: String = "ABCD", expiresAt: String = "2099-01-01T00:00:00Z", token: String? = nil) -> Data {
        let tokenJSON = token.map { "\"\($0)\"" } ?? "null"
        return Data(#"{"id":\#(id),"code":"\#(code)","expiresAt":"\#(expiresAt)","authToken":\#(tokenJSON)}"#.utf8)
    }
}
