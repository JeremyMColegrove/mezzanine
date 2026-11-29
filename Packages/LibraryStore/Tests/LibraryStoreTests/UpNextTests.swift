import Foundation
import MediaCore
import Testing
@testable import LibraryStore

/// The "Up Next" row: the next episode of shows watched recently.
@Suite struct UpNextTests {
    static func episode(_ key: String, show: String, season: Int, index: Int,
                        played: TimeInterval? = nil, resume: TimeInterval? = nil) -> MediaItem {
        var item = Make.episode(key, key, show: show, season: "\(show)-\(season)", index: index)
        item.parentIndex = season
        if let played {
            item.lastPlayedAt = Make.date(played)
            if resume == nil { item.playCount = 1 }
        }
        item.resumePosition = resume
        return item
    }

    static func store(_ episodes: [MediaItem]) async throws -> LibraryStore {
        let shows = Set(episodes.compactMap(\.grandparentID?.key)).map { Make.show($0, $0) }
        return try await LibraryStore.with(shows + episodes, libraries: [.shows()])
    }

    /// Home's "New Episodes": shows ordered by their newest episode; shows not cached are left out.
    @Test func showsWithTheNewestEpisodesFirst() async throws {
        func added(_ key: String, show: String, at time: TimeInterval) -> MediaItem {
            var item = Self.episode(key, show: show, season: 1, index: Int(time))
            item.addedAt = Make.date(time)
            return item
        }
        var orphan = added("o1", show: "orphan", at: 900)
        orphan.grandparentID = ItemID(serverID: orphan.id.serverID, key: "missing")
        let store = try await Self.store([
            added("a1", show: "a", at: 100), added("a2", show: "a", at: 400),
            added("b1", show: "b", at: 300),
            added("c1", show: "c", at: 500),
        ])
        try await store.upsert([orphan], in: .shows())
        #expect(try await store.recentlyAddedShows().map(\.id.key) == ["c", "a", "b"])
        #expect(try await store.recentlyAddedShows(limit: 1).map(\.id.key) == ["c"])
    }

    @Test func nextEpisodeAfterTheLastPlayed() async throws {
        let store = try await Self.store([
            Self.episode("a1", show: "a", season: 1, index: 1, played: 100),
            Self.episode("a2", show: "a", season: 1, index: 2, played: 200),
            Self.episode("a3", show: "a", season: 1, index: 3),
            Self.episode("a4", show: "a", season: 1, index: 4),
        ])
        #expect(try await store.upNext(since: Make.date(0)).map(\.id.key) == ["a3"])
    }

    @Test func crossesIntoTheNextSeasonAndSkipsSpecials() async throws {
        let store = try await Self.store([
            Self.episode("s0", show: "b", season: 0, index: 1),
            Self.episode("b1", show: "b", season: 1, index: 9, played: 100),
            Self.episode("b2", show: "b", season: 2, index: 1),
        ])
        #expect(try await store.upNext(since: Make.date(0)).map(\.id.key) == ["b2"])
    }

    @Test func showsInProgressAreLeftToContinueWatching() async throws {
        let store = try await Self.store([
            Self.episode("c1", show: "c", season: 1, index: 1, played: 100, resume: 600),
            Self.episode("c2", show: "c", season: 1, index: 2),
        ])
        #expect(try await store.upNext(since: Make.date(0)).isEmpty)
    }

    @Test func mostRecentShowFirstAndOldShowsDropOut() async throws {
        let store = try await Self.store([
            Self.episode("old1", show: "old", season: 1, index: 1, played: 10),
            Self.episode("old2", show: "old", season: 1, index: 2),
            Self.episode("x1", show: "x", season: 1, index: 1, played: 300),
            Self.episode("x2", show: "x", season: 1, index: 2),
            Self.episode("y1", show: "y", season: 1, index: 1, played: 500),
            Self.episode("y2", show: "y", season: 1, index: 2),
            Self.episode("done", show: "z", season: 1, index: 1, played: 400),
        ])
        #expect(try await store.upNext(since: Make.date(100)).map(\.id.key) == ["y2", "x2"])
    }
}
