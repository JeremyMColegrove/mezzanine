import Foundation
import MediaCore
import MediaCoreTestSupport
import Testing
@testable import LibraryStore

/// Items mapped from the real server (Fixtures/canonical) survive a trip through the cache unchanged,
/// and their catalogue IDs find the same title on another server.
@Suite struct CanonicalFixtureTests {
    static let serverID = "machine-1"

    func load(_ name: String) throws -> [MediaItem] {
        try CanonicalFixtures.load([MediaItem].self, name)
    }

    @Test func listingsRoundTrip() async throws {
        let movies = try load("movies-page")
        let shows = try load("shows-page") + load("seasons") + load("episodes")
        let libraries = [Library.movies(Self.serverID, id: "2"), Library.shows(Self.serverID, id: "3")]
        let store = try await LibraryStore.with(movies + shows, libraries: libraries)
        for item in movies + shows {
            #expect(try await store.item(item.id) == item, "\(item.id) changed in the cache")
        }
    }

    @Test func detailRoundTripKeepsStreamsAndDynamicRange() async throws {
        let detail = try CanonicalFixtures.load(MediaItemDetail.self, "detail-dv-p7-truehd-atmos")
        let library = Library(id: "6", serverID: Self.serverID, title: "Other Videos", type: .movie, updatedAt: nil)
        var item = detail.item
        if item.type != .movie { item = item.retyped(.movie) }
        let store = try await LibraryStore.with([item], libraries: [library])
        #expect(try await store.item(item.id) == item)
        var filter = LibraryFilter()
        filter.dynamicRanges = [.dolbyVision]
        filter.atmos = true
        #expect(try await store.keys(filter) == [item.id.key])
    }

    @Test func sameTitleOnAnotherServerIsFoundByExternalID() async throws {
        let movie = try #require(try load("movies-page").first)
        var copy = movie.moved(to: serverB, key: "999")
        copy.media = []
        let store = try await LibraryStore.with([movie, copy], libraries: [.movies(Self.serverID, id: "2"), .movies(serverB)])
        #expect(try await store.otherSources(of: movie.id).map(\.id) == [copy.id])
        #expect(try await store.otherSources(of: copy.id).map(\.id) == [movie.id])
    }
}

extension MediaItem {
    /// A copy with another identity, keeping every other field.
    func moved(to serverID: String, key: String) -> MediaItem { copy(id: ItemID(serverID: serverID, key: key), type: type) }
    func retyped(_ type: ItemType) -> MediaItem { copy(id: id, type: type) }

    private func copy(id: ItemID, type: ItemType) -> MediaItem {
        // `id` and `type` are `let`: go through Codable to change them.
        let encoder = JSONEncoder()
        var json = (try? JSONSerialization.jsonObject(with: encoder.encode(self)) as? [String: Any]) ?? [:]
        json["id"] = ["serverID": id.serverID, "key": id.key]
        json["type"] = type.rawValue
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
