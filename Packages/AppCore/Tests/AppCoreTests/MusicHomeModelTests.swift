import Foundation
@testable import LibraryStore
import MediaCore
import Testing
@testable import AppCore

@MainActor
@Suite struct MusicHomeModelTests {
    nonisolated static let day: TimeInterval = 24 * 3600
    nonisolated static let now = Date(timeIntervalSince1970: 400 * day)
    static let library = Library(id: "3", serverID: "s", title: "Music", type: .artist, updatedAt: nil)

    static func id(_ key: String) -> ItemID { ItemID(serverID: "s", key: key) }

    static func album(_ key: String, added: TimeInterval, cover: Bool = true) -> MediaItem {
        var item = MediaItem(id: id(key), type: .album, title: key)
        item.parentID = id("artist")
        item.parentTitle = "Lantern Coast"
        item.year = 1994
        item.addedAt = Date(timeIntervalSince1970: added)
        item.primaryImage = cover ? ImageRef(rawValue: "/thumb/\(key)") : nil
        return item
    }

    static func song(_ key: String, album: String, index: Int, plays: Int? = nil, playedDaysAgo: Double? = nil) -> MediaItem {
        var item = MediaItem(id: id(key), type: .track, title: key)
        item.parentID = id(album)
        item.grandparentID = id("artist")
        item.index = index
        item.playCount = plays
        item.lastPlayedAt = playedDaysAgo.map { now.addingTimeInterval(-$0 * day) }
        return item
    }

    static func store(_ items: [MediaItem]) async throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        try await store.saveLibraries([library], serverID: "s")
        var artist = MediaItem(id: id("artist"), type: .artist, title: "Lantern Coast")
        artist.lastPlayedAt = now.addingTimeInterval(-day)
        try await store.upsert([artist] + items, in: library)
        return store
    }

    /// Played songs: Recently Played, Your Top Songs (most played first), On Repeat in the hero
    /// ahead of the new albums, Forgotten Favourites for old favourites, and the artist row.
    @Test func listeningRowsAndHero() async throws {
        var songs = (1...8).map { Self.song("r\($0)", album: "a", index: $0, plays: $0, playedDaysAgo: Double($0)) }
        songs.append(Self.song("old", album: "b", index: 1, plays: 20, playedDaysAgo: 300))
        songs.append(Self.song("never", album: "b", index: 2))
        let store = try await Self.store([Self.album("a", added: 10), Self.album("b", added: 20),
                                          Self.album("bare", added: 30, cover: false)] + songs)
        let model = MusicHomeModel(store: store, now: { Self.now })
        await model.reload()

        #expect(model.hasLoaded)
        #expect(model.rows.map(\.id) == ["recentlyPlayed", "topSongs", "recentlyAdded", "artists", "forgotten"])
        #expect(model.rows[0].songs.map(\.id.key) == ["r1", "r2", "r3", "r4", "r5", "r6", "r7", "r8", "old"])
        #expect(model.rows[1].songs.first?.id.key == "old")
        #expect(model.rows[1].isRanked)
        #expect(model.rows[4].songs.map(\.id.key) == ["old"])
        // On Repeat, then the new albums with a cover, newest first.
        #expect(model.featured.map(\.album.id.key) == ["a", "b", "a"])
        let onRepeat = try #require(model.featured.first)
        #expect(onRepeat.id == "onRepeat")
        #expect(onRepeat.songs?.map(\.id.key) == ["r8", "r7", "r6", "r5", "r4", "r3", "r2", "r1"])
        #expect(onRepeat.album.id.key == "a")
        // The album without a cover isn't featured.
        #expect(!model.featured.contains { $0.album.id.key == "bare" })
    }

    /// Too little listening: no On Repeat, and no listening rows at all on a fresh library.
    @Test func freshLibraryShowsAlbumsOnly() async throws {
        let store = try await Self.store([Self.album("a", added: 10), Self.song("s", album: "a", index: 1)])
        let model = MusicHomeModel(store: store, now: { Self.now })
        await model.reload()
        #expect(model.rows.map(\.id) == ["recentlyAdded", "artists"])
        #expect(model.featured.map(\.title) == ["a"])
        #expect(model.featured.first?.subtitle == "Lantern Coast · 1994")
    }

    /// A finished song shows up after `reloadListening`, without replanning.
    @Test func reloadListeningPicksUpAPlay() async throws {
        let store = try await Self.store([Self.album("a", added: 10), Self.song("s", album: "a", index: 1)])
        let model = MusicHomeModel(store: store, now: { Self.now })
        await model.reload()
        try await store.updateWatchState(Self.id("s"), playCount: 1, resumePosition: nil, lastPlayedAt: Self.now)
        await model.reloadListening()
        #expect(model.rows.first?.id == "recentlyPlayed")
        #expect(model.rows.first?.songs.map(\.id.key) == ["s"])
    }

    /// The planner's genre, decade and artist rows become mixes named for their theme.
    @Test func mixesNameTheirTheme() {
        func facts(_ key: String, artist: String, genres: [String] = []) -> TitleFacts {
            var fact = TitleFacts(id: Self.id(key), type: .album, title: key)
            fact.artist = artist
            fact.genres = genres
            return fact
        }
        let all = [facts("1", artist: "Ida Wren", genres: ["Hip-Hop"]), facts("2", artist: "Mara Quill", genres: ["Hip-Hop"]),
                   facts("3", artist: "Mara Quill", genres: ["Hip-Hop"]), facts("4", artist: "Pell Arcade")]
        let planned = [
            HomeRowPlanner.PlannedRow(id: "music|recent", title: "Recently Added Albums", items: all.map(\.id)),
            HomeRowPlanner.PlannedRow(id: "music|genre|hip-hop", title: "Hip-Hop Albums", items: all.prefix(3).map(\.id)),
            HomeRowPlanner.PlannedRow(id: "music|decade|1990", title: "1990s Albums", items: all.prefix(2).map(\.id)),
            HomeRowPlanner.PlannedRow(id: "music|artist|mara quill", title: "More from Mara Quill", items: [all[1].id, all[2].id]),
            HomeRowPlanner.PlannedRow(id: "collection|x", title: "X", items: all.map(\.id)),
        ]
        let mixes = MusicHomeModel.mixes(from: planned, facts: all)
        #expect(mixes.map(\.title) == ["Hip-Hop Mix", "1990s Mix", "Mara Quill Mix"])
        #expect(mixes.map(\.subtitle) == ["Mara Quill and Ida Wren", "Ida Wren and Mara Quill", "2 albums"])
        #expect(mixes[0].albums == all.prefix(3).map(\.id))
    }
}

private extension MusicHomeModel.Row {
    var songs: [MediaItem] {
        if case let .songs(items, _) = content { return items }
        return []
    }

    var isRanked: Bool {
        if case let .songs(_, ranked) = content { return ranked }
        return false
    }
}
