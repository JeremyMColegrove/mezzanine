import Foundation
import MediaCore
import Testing
@testable import LibraryStore

/// The profile page's watch time, movies watched and shows started.
@Suite struct WatchStatsTests {
    static func movie(_ key: String, _ title: String, server: String = serverA, plays: Int? = nil,
                      resume: TimeInterval? = nil) -> MediaItem {
        Make.movie(key, title, server: server) { item in
            item.duration = 6_000
            item.playCount = plays
            item.resumePosition = resume
        }
    }

    static func episode(_ key: String, show: String, index: Int, server: String = serverA, plays: Int? = nil,
                        resume: TimeInterval? = nil) -> MediaItem {
        var item = Make.episode(key, key, show: show, season: "\(show)-1", index: index, server: server)
        item.duration = 1_000
        item.playCount = plays
        item.resumePosition = resume
        return item
    }

    @Test func emptyLibrary() async throws {
        let store = try await LibraryStore.with([])
        #expect(try await store.watchStats() == WatchStats())
    }

    @Test func countsPlaysAndProgress() async throws {
        let store = try await LibraryStore.with([
            Self.movie("m1", "Alien", plays: 2),
            Self.movie("m2", "Heat", resume: 500),
            Self.movie("m3", "Ran"),
            Make.show("s1", "Lost"), Make.show("s2", "Fargo"), Make.show("s3", "Dark"),
            Self.episode("e1", show: "s1", index: 1, plays: 1),
            Self.episode("e2", show: "s1", index: 2, resume: 250),
            Self.episode("e3", show: "s2", index: 1, resume: 100),
            Self.episode("e4", show: "s3", index: 1),
        ], libraries: [.movies(), .shows()])
        let stats = try await store.watchStats()
        // 2 × 6000 + 500 for movies, 1000 + 250 + 100 for episodes.
        #expect(stats.watchTime == 13_850)
        // Heat is only started; Dark has nothing played.
        #expect(stats.movies == 1)
        #expect(stats.shows == 2)
    }

    @Test func aTitleOnTwoServersCountsOnce() async throws {
        let store = try await LibraryStore.with([
            Self.movie("m1", "Alien", plays: 1),
            Self.movie("m1", "Alien", server: serverB, plays: 2),
            Make.show("s1", "Lost"), Make.show("s1", "Lost", server: serverB),
            Self.episode("e1", show: "s1", index: 1, plays: 1),
            Self.episode("e1", show: "s1", index: 1, server: serverB, plays: 1),
            Self.episode("e2", show: "s1", index: 2, server: serverB, plays: 1),
        ], libraries: [.movies(), .shows(), .movies(serverB), .shows(serverB, id: "5")])
        let stats = try await store.watchStats()
        #expect(stats.watchTime == 12_000 + 2_000)
        #expect(stats.movies == 1)
        #expect(stats.shows == 1)
    }
}
