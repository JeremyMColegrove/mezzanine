import Foundation
import MediaCore
import Testing
@testable import LibraryStore

/// The Music home's queries: songs by how often and when they were played, and an album row's songs.
@Suite struct MusicQueryTests {
    static func track(_ key: String, album: String, disc: Int = 1, index: Int, plays: Int? = nil,
                      played: TimeInterval? = nil) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: serverA, key: key), type: .track, title: key)
        item.parentID = ItemID(serverID: serverA, key: album)
        item.grandparentID = ItemID(serverID: serverA, key: "artist")
        item.parentIndex = disc
        item.index = index
        item.playCount = plays
        item.lastPlayedAt = played.map(Make.date)
        return item
    }

    static func store(_ tracks: [MediaItem]) async throws -> LibraryStore {
        try await LibraryStore.with(tracks, libraries: [.music()])
    }

    static func songs(_ change: (inout LibraryFilter) -> Void) -> LibraryFilter {
        var filter = LibraryFilter()
        filter.types = [.track]
        change(&filter)
        return filter
    }

    @Test func mostPlayedFirstNeverPlayedLast() async throws {
        let store = try await Self.store([
            Self.track("a", album: "x", index: 1, plays: 3),
            Self.track("b", album: "x", index: 2),
            Self.track("c", album: "x", index: 3, plays: 9),
        ])
        let filter = Self.songs { $0.sort = LibrarySort(.playCount, ascending: false) }
        #expect(try await store.keys(filter) == ["c", "a", "b"])
    }

    /// On Repeat (played lately), Forgotten Favourites (played a lot, not lately).
    @Test func playedDatesAndPlayCount() async throws {
        let store = try await Self.store([
            Self.track("recent", album: "x", index: 1, plays: 2, played: 900),
            Self.track("old", album: "x", index: 2, plays: 8, played: 100),
            Self.track("oldOnce", album: "x", index: 3, plays: 1, played: 100),
            Self.track("never", album: "x", index: 4),
        ])
        #expect(try await store.keys(Self.songs { $0.playedAfter = Make.date(500) }) == ["recent"])
        #expect(try await store.keys(Self.songs {
            $0.playedBefore = Make.date(500)
            $0.minimumPlayCount = 3
        }) == ["old"])
    }

    /// Album by album in the order asked for, each disc by disc; other albums' songs left out.
    @Test func tracksOfAlbumsInOrder() async throws {
        let store = try await Self.store([
            Self.track("x2", album: "x", index: 2),
            Self.track("x1", album: "x", index: 1),
            Self.track("y-d2", album: "y", disc: 2, index: 1),
            Self.track("y-d1", album: "y", disc: 1, index: 5),
            Self.track("z1", album: "z", index: 1),
        ])
        let albums = ["y", "x"].map { ItemID(serverID: serverA, key: $0) }
        #expect(try await store.tracks(inAlbums: albums).map(\.id.key) == ["y-d1", "y-d2", "x1", "x2"])
        #expect(try await store.tracks(inAlbums: []).isEmpty)
    }
}
