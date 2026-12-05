import Foundation
@testable import LibraryStore
import MediaCore
import Testing
@testable import AppCore

@MainActor
@Suite struct HomeModelTests {
    static func movie(_ key: String, added: TimeInterval, backdrop: Bool = true, logo: Bool = false, resume: TimeInterval? = nil,
                      played: TimeInterval? = nil) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: "s", key: key), type: .movie, title: key)
        item.addedAt = Date(timeIntervalSince1970: added)
        item.updatedAt = Date(timeIntervalSince1970: 1)
        item.duration = 6000
        item.backdrop = backdrop ? ImageRef(rawValue: "/art/\(key)") : nil
        item.logo = logo ? ImageRef(rawValue: "/logo/\(key)") : nil
        item.resumePosition = resume
        item.lastPlayedAt = played.map { Date(timeIntervalSince1970: $0) }
        return item
    }

    @Test func rowsAndFeatured() async throws {
        let store = try LibraryStore.inMemory()
        let library = Library(id: "1", serverID: "s", title: "Movies", type: .movie, updatedAt: nil)
        try await store.saveLibraries([library], serverID: "s")
        try await store.upsert([
            Self.movie("old", added: 10, logo: true),
            Self.movie("new", added: 30),
            Self.movie("newest", added: 40, logo: true),
            Self.movie("started", added: 20, logo: true, resume: 600, played: 50),
            Self.movie("bare", added: 35, backdrop: false),
        ], in: library)
        let home = HomeModel(store: store, now: { Date(timeIntervalSince1970: 100) })
        await home.reload()
        #expect(home.rows.map(\.kind) == [.continueWatching, .recentlyAddedMovies])
        #expect(home.rows.first?.items.map(\.id.key) == ["started"])
        #expect(home.rows.last?.items.map(\.id.key) == ["newest", "bare", "new", "started", "old"])
        // Logos first, never what's in Continue Watching, never without a backdrop.
        #expect(home.featured.map(\.id.key) == ["newest", "old", "new"])
    }

    @Test func featuredFallsBackWhenEveryNewTitleIsStarted() async throws {
        let store = try LibraryStore.inMemory()
        let library = Library(id: "1", serverID: "s", title: "Movies", type: .movie, updatedAt: nil)
        try await store.saveLibraries([library], serverID: "s")
        try await store.upsert([
            Self.movie("startedA", added: 20, logo: true, resume: 600, played: 50),
            Self.movie("startedB", added: 30, resume: 600, played: 60),
            Self.movie("bare", added: 35, backdrop: false),
        ], in: library)
        let home = HomeModel(store: store, now: { Date(timeIntervalSince1970: 100) })
        await home.reload()
        // Nothing fresh to feature: the started titles hold the hero rather than leave it empty.
        #expect(home.featured.map(\.id.key) == ["startedA", "startedB"])
    }

    @Test func ratingsReadTheWayProvidersWriteThem() {
        var item = MediaItem(id: ItemID(serverID: "s", key: "1"), type: .movie, title: "T")
        item.ratings = [
            Rating(provider: .tmdb, kind: .audience, value: 8.5),
            Rating(provider: .rottenTomatoes, kind: .critic, value: 7.3, isPositive: true),
            Rating(provider: .imdb, kind: .audience, value: 8.7),
        ]
        let texts = ItemText.ratings(item)
        #expect(texts.map(\.label) == ["IMDb", "RT", "TMDB"])
        #expect(texts.map(\.value) == ["8.7", "73%", "85%"])
        #expect(texts[1].isPositive == true)
    }
}
