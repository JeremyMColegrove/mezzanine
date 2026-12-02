import Foundation
import MediaCore
import MediaCoreTestSupport
import Testing
@testable import LibraryStore

@Suite struct PlaylistStoreTests {
    let store: LibraryStore
    let clock = SyncTests.Clock()
    let sync: LibrarySync
    let backend = FakeBackend(libraries: [.music()])
    let server = FakePlaylistServer(serverID: serverA)

    init() throws {
        store = try LibraryStore.inMemory()
        let clock = clock
        sync = LibrarySync(store: store, now: { clock.now })
        backend.playlistServer = server
        backend.set(Self.tracks, in: .music(), type: .track)
    }

    static func track(_ key: String, plays: Int? = nil) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: serverA, key: key), type: .track, title: "Song \(key)")
        item.parentID = ItemID(serverID: serverA, key: "album")
        item.duration = 200
        item.updatedAt = Make.date(1_000)
        item.playCount = plays
        return item
    }

    static let tracks = (1...5).map { track("t\($0)") }

    func titles(_ id: PlaylistID) async throws -> [String]? {
        try await store.entries(of: id)?.map(\.item.title)
    }

    @Test func firstSyncSavesEveryPlaylistWithItsEntries() async throws {
        let road = server.seed("Road Trip", items: Array(Self.tracks[0..<3]))
        let empty = server.seed("Empty")
        let report = try await sync.sync(backend)
        #expect(report.playlists == SyncReport.Playlists(listed: 2, fetched: 2, removed: 0, skipped: 0))
        #expect(try await store.playlists().map(\.title) == ["Empty", "Road Trip"])
        #expect(try await titles(road.id) == ["Song t1", "Song t2", "Song t3"])
        #expect(try await titles(empty.id) == [], "fetched and empty, not unknown")
        #expect(try await store.playlist(road.id)?.itemCount == 3)
    }

    @Test func unchangedPlaylistsAreNotFetchedAgain() async throws {
        server.seed("Road Trip", items: [Self.tracks[0]])
        _ = try await sync.sync(backend)
        let fetches = server.entryFetches.count
        clock.advance(60)
        let report = try await sync.sync(backend)
        #expect(report.playlists?.fetched == 0)
        #expect(server.entryFetches.count == fetches)
    }

    @Test func aPlaylistChangedElsewhereIsFetchedAgain() async throws {
        let road = server.seed("Road Trip", items: [Self.tracks[0]])
        _ = try await sync.sync(backend)
        server.advance(5)
        _ = try await server.add([Self.tracks[1]], to: road)
        clock.advance(60)
        let report = try await sync.sync(backend)
        #expect(report.playlists?.fetched == 1)
        #expect(try await titles(road.id) == ["Song t1", "Song t2"])
    }

    /// Plex's updatedAt has whole seconds: an edit in the same second as the last fetch leaves it
    /// as it was, but the count (or duration) still gives it away.
    @Test func aSameSecondEditIsCaughtByTheCount() async throws {
        let road = server.seed("Road Trip", items: [Self.tracks[0]])
        _ = try await sync.sync(backend)
        server.tamper(road.id, touch: false) { $0.append(PlaylistEntry(id: PlaylistEntryID(rawValue: "x"), item: Self.tracks[4])) }
        clock.advance(60)
        _ = try await sync.sync(backend)
        #expect(try await titles(road.id) == ["Song t1", "Song t5"])
    }

    @Test func aPlaylistDeletedOnTheServerIsDeletedHere() async throws {
        let road = server.seed("Road Trip", items: [Self.tracks[0]])
        server.seed("Keep")
        _ = try await sync.sync(backend)
        try await server.delete(road.id)
        clock.advance(60)
        let report = try await sync.sync(backend)
        #expect(report.playlists?.removed == 1)
        #expect(try await store.playlists().map(\.title) == ["Keep"])
        #expect(try await store.entries(of: road.id) == nil)
    }

    /// A sync that listed or fetched before an edit made here doesn't overwrite it; the next
    /// one brings the server's version (which by then includes the edit).
    @Test func anEditMadeHereSurvivesAnOlderSync() async throws {
        let road = server.seed("Road Trip", items: Array(Self.tracks[0..<2]))
        _ = try await sync.sync(backend)
        var entries = try #require(try await store.entries(of: road.id))
        entries.reverse()
        var renamed = road
        renamed.title = "Road Trip 2"
        try await store.savePlaylist(renamed, editedAt: clock.now + 30)
        try await store.saveEntries(entries, of: road.id, editedAt: clock.now + 30)
        server.advance(5)
        server.tamper(road.id) { $0.append(PlaylistEntry(id: PlaylistEntryID(rawValue: "x"), item: Self.tracks[4])) }

        clock.advance(10) // the sync starts before the edit's time
        _ = try await sync.sync(backend)
        #expect(try await titles(road.id) == ["Song t2", "Song t1"])
        #expect(try await store.playlist(road.id)?.title == "Road Trip 2")

        clock.advance(60)
        _ = try await sync.sync(backend)
        #expect(try await titles(road.id) == ["Song t1", "Song t2", "Song t5"])
        #expect(try await store.playlist(road.id)?.title == "Road Trip")
    }

    /// A listing asked for before a playlist was created here doesn't have it: it stays.
    @Test func aPlaylistCreatedHereSurvivesAnOlderListing() async throws {
        let created = try await server.create(title: "New", kind: .audio, items: [])
        try await store.savePlaylist(created, editedAt: clock.now + 30)
        _ = try await store.savePlaylistListing([], serverID: serverA, listedAt: clock.now)
        #expect(try await store.playlist(created.id) != nil)
        _ = try await store.savePlaylistListing([], serverID: serverA, listedAt: clock.now + 60)
        #expect(try await store.playlist(created.id) == nil, "a newer listing without it deletes it")
    }

    /// A rename (or new picture) of a playlist whose entries were never fetched leaves them unknown,
    /// so opening it still fetches them rather than showing it empty.
    @Test func aRenameDoesNotMakeEntriesKnown() async throws {
        let road = server.seed("Road Trip", items: [Self.tracks[0]])
        _ = try await store.savePlaylistListing([road], serverID: serverA, listedAt: clock.now)
        #expect(try await store.entries(of: road.id) == nil)
        var renamed = road
        renamed.title = "Road Trip 2"
        try await store.savePlaylist(renamed, editedAt: clock.now + 30)
        #expect(try await store.entries(of: road.id) == nil)
    }

    @Test func membershipCountsHowManyOfTheItemsEachPlaylistHolds() async throws {
        let road = server.seed("Road Trip", items: Array(Self.tracks[0..<3]))
        let one = server.seed("One", items: [Self.tracks[1]])
        server.seed("None", items: [Self.tracks[4]])
        _ = try await sync.sync(backend)
        let album = Array(Self.tracks[0..<3]).map(\.id)
        #expect(try await store.playlistMembership(of: album) == [road.id: 3, one.id: 1])
        #expect(try await store.playlistMembership(of: [ItemID(serverID: serverB, key: "t1")]).isEmpty,
                "another server's song with the same key isn't in this server's playlists")
        #expect(try await store.playlistMembership(of: []).isEmpty)
    }

    @Test func entriesShowTheLibrarysWatchState() async throws {
        backend.update(in: .music(), type: .track) { $0[0].playCount = 7 }
        let road = server.seed("Road Trip", items: [Self.tracks[0], Self.track("elsewhere", plays: 2)])
        _ = try await sync.sync(backend)
        let entries = try #require(try await store.entries(of: road.id))
        #expect(entries.map(\.item.playCount) == [7, 2], "the library's count where cached, else the entry's own")
    }

    @Test func orders() async throws {
        let a = server.seed("Alpha")
        server.advance(10)
        let b = server.seed("Bravo")
        server.advance(10)
        let c = server.seed("charlie")
        _ = try await sync.sync(backend)
        #expect(try await store.playlists(order: .title).map(\.title) == ["Alpha", "Bravo", "charlie"])
        #expect(try await store.playlists(order: .recentlyAdded).map(\.title) == ["charlie", "Bravo", "Alpha"])

        server.advance(10)
        _ = try await server.update(a.id, title: nil, summary: "edited")
        clock.advance(60)
        _ = try await sync.sync(backend)
        #expect(try await store.playlists(order: .recentlyUpdated).map(\.title) == ["Alpha", "charlie", "Bravo"])

        try await store.markPlaylistPlayed(b.id, at: Make.date(2_000_000))
        #expect(try await store.playlists(order: .recentlyPlayed, limit: 2).map(\.title) == ["Bravo", "Alpha"],
                "played first, then most recently changed")
        #expect(try await store.playlist(b.id)?.lastPlayedAt == Make.date(2_000_000))
        _ = c
    }

    @Test func kindFilter() async throws {
        server.seed("Songs")
        server.seed("Films", kind: .video)
        _ = try await sync.sync(backend)
        #expect(try await store.playlists(kind: .video).map(\.title) == ["Films"])
        #expect(try await store.playlists(kind: .audio).map(\.title) == ["Songs"])
    }

    @Test func aFailedPlaylistListingLeavesTheLibrarySynced() async throws {
        server.seed("Road Trip")
        server.failNext(MediaError.serverUnreachable)
        let report = try await sync.sync(backend)
        #expect(report.playlists == nil)
        #expect(report.entries.count == 3)
        #expect(try await store.playlists().isEmpty)
    }

    @Test func aBackendWithoutPlaylistsSyncsWithoutThem() async throws {
        backend.playlistServer = nil
        let report = try await sync.sync(backend)
        #expect(report.playlists == nil)
    }

    /// Smart playlists refill without saying so: opening one fetches it again.
    @Test func refreshFetchesASmartPlaylistThatChangedSilently() async throws {
        let smart = server.seed("Most Played", smart: true, items: [Self.tracks[0]])
        _ = try await sync.sync(backend)
        server.tamper(smart.id, touch: false) { $0 = [PlaylistEntry(id: PlaylistEntryID(rawValue: "item-t3"), item: Self.tracks[2])] }
        let entries = try await sync.refreshEntries(of: smart.id, backend: server)
        #expect(entries.map(\.item.title) == ["Song t3"])
        #expect(try await titles(smart.id) == ["Song t3"])
    }

    @Test func refreshingAPlaylistDeletedElsewhereForgetsIt() async throws {
        let road = server.seed("Road Trip")
        _ = try await sync.sync(backend)
        try await server.delete(road.id)
        await #expect(throws: MediaError.notFound) { try await sync.refreshEntries(of: road.id, backend: server) }
        #expect(try await store.playlist(road.id) == nil)
    }

    @Test func playlistsCreatedHereAreKnownBeforeAnySync() async throws {
        let created = try await server.create(title: "New", kind: .audio, items: [Self.tracks[0]])
        try await store.savePlaylist(created)
        #expect(try await store.entries(of: created.id) == nil, "its fields alone say nothing about its entries")
        try await store.saveEntries([], of: created.id)
        #expect(try await store.entries(of: created.id) == [], "saved here: known and empty")
        try await store.saveEntries(try await SyncTests.collect(server.entries(of: created.id)), of: created.id)
        #expect(try await titles(created.id) == ["Song t1"])
        try await store.deletePlaylist(created.id)
        #expect(try await store.playlists().isEmpty)
    }

    @Test func forgettingAServerForgetsItsPlaylists() async throws {
        server.seed("Road Trip", items: [Self.tracks[0]])
        _ = try await sync.sync(backend)
        try await store.removeServer(serverA)
        #expect(try await store.playlists().isEmpty)
        #expect(try await store.playlistMembership(of: [Self.tracks[0].id]).isEmpty)
    }
}

extension SyncTests {
    static func collect<T>(_ stream: AsyncThrowingStream<[T], Error>) async throws -> [T] {
        var all: [T] = []
        for try await page in stream { all += page }
        return all
    }
}
