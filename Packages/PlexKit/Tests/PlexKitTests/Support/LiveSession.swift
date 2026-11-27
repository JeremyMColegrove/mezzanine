import Foundation
import MediaCore
import Testing
@testable import PlexKit

/// The real Plex account the integration tests use.
///
/// Comes from, in order:
/// 1. `PLEX_TEST_TOKEN` (and optional `PLEX_TEST_URL`, `PLEX_CLIENT_ID`) in the environment;
/// 2. the session the Debug Mac app writes after you sign in:
///    `~/Library/Application Support/StreamarrDev/session.json` (see AppCore/DeveloperSession.swift).
struct LiveSession: Sendable {
    let token: String
    let clientIdentifier: String
    /// Optional override for the server under test; otherwise tests pick one from the account.
    let serverURL: URL?

    static let current: LiveSession? = load()

    /// Only the Debug Mac app writes this file, so it is only looked for on macOS.
    static var sessionFile: URL? {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/StreamarrDev/session.json")
        #else
        nil
        #endif
    }

    private static func load() -> LiveSession? {
        let environment = ProcessInfo.processInfo.environment
        let serverURL = environment["PLEX_TEST_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
        if let token = environment["PLEX_TEST_TOKEN"], !token.isEmpty {
            return LiveSession(token: token, clientIdentifier: environment["PLEX_CLIENT_ID"] ?? "streamarr-integration-tests", serverURL: serverURL)
        }
        guard let sessionFile, let data = try? Data(contentsOf: sessionFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String,
              let clientIdentifier = json["clientIdentifier"] as? String
        else { return nil }
        return LiveSession(token: token, clientIdentifier: clientIdentifier, serverURL: serverURL)
    }

    var client: ClientInfo {
        ClientInfo(version: "0.1.0-tests", clientIdentifier: clientIdentifier, platform: "macOS",
                       platformVersion: "15.0", device: "Mac", deviceName: "Streamarr Integration Tests")
    }

    /// `RECORD=1` saves scrubbed responses into Fixtures/plex.
    static var recording: Bool { ProcessInfo.processInfo.environment["RECORD"] == "1" }

    static func record(_ data: Data, as path: String) throws {
        guard recording else { return }
        let url = PlexFixtures.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FixtureScrubber().scrub(data).write(to: url)
    }
}

extension Tag {
    @Tag static var integration: Self
}
