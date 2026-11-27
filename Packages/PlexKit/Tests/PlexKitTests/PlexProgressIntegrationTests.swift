import Foundation
import MediaCore
import Testing
@testable import PlexKit

extension LiveSession {
    /// Tests that write to the server run only when asked:
    /// PLEX_TEST_MUTATIONS=1 PLEX_TEST_ITEM=<ratingKey of a movie or episode>.
    static var mutationItem: String? {
        let env = ProcessInfo.processInfo.environment
        guard current != nil, env["PLEX_TEST_MUTATIONS"] == "1" else { return nil }
        return env["PLEX_TEST_ITEM"]
    }
}

/// Verifies progress reporting and watched state on the real server. The item's original watched
/// state and resume point are restored afterwards (even if a check fails), but Plex keeps a
/// play-history entry from the scrobble.
@Suite(.tags(.integration), .enabled(if: LiveSession.mutationItem != nil,
    "Writes to the server: set PLEX_TEST_MUTATIONS=1 and PLEX_TEST_ITEM=<ratingKey> to run"))
struct PlexProgressIntegrationTests {
    @Test func timelineAndWatchedStateRoundTrip() async throws {
        let ratingKey = try #require(LiveSession.mutationItem)
        let api = try await PlexServerIntegrationTests().backend()
        let id = ItemID(serverID: api.serverID, key: ratingKey)
        let original = try await api.item(id).item
        let duration = try #require(original.duration, "item has no duration")

        func restore() async throws {
            try await api.markWatched(id, watched: original.isWatched)
            if let offset = original.resumePosition {
                try await api.reportProgress(PlaybackProgress(item: id, state: .stopped, position: offset, duration: duration))
            }
        }

        do {
            // Progress: report a resume point and read it back.
            let point = min(120, duration / 2)
            try await api.reportProgress(PlaybackProgress(item: id, state: .playing, position: point, duration: duration))
            try await api.reportProgress(PlaybackProgress(item: id, state: .stopped, position: point, duration: duration))
            let resume = try await api.item(id).item.resumePosition
            #expect(abs((resume ?? 0) - point) < 2, "resume point should be ~\(point)s, got \(String(describing: resume))")

            // Watched, then unwatched.
            try await api.markWatched(id, watched: true)
            #expect(try await api.item(id).item.isWatched)
            try await api.markWatched(id, watched: false)
            #expect(try await !api.item(id).item.isWatched)
        } catch {
            try? await restore()
            throw error
        }
        try await restore()
    }
}
