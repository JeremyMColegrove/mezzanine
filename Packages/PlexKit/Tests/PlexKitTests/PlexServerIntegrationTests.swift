import Foundation
import MediaCore
import Testing
@testable import PlexKit

/// Walks the real server end to end. Skipped without a `LiveSession`. RECORD=1 re-records
/// Fixtures/plex/server/*.json (scrubbed).
@Suite(.tags(.integration), .enabled(if: LiveSession.current != nil, "No Plex session: sign in with the Debug Mac app, or set PLEX_TEST_TOKEN"))
struct PlexServerIntegrationTests {
    let session = LiveSession.current!

    func backend() async throws -> PlexServerAPI {
        let servers = try await PlexAccountAPI(client: session.client).servers(token: session.token)
        let server = try #require(servers.first(where: \.owned) ?? servers.first, "account has no servers")
        let connection: ServerConnection
        if let url = session.serverURL {
            connection = ServerConnection(server: server, baseURL: url, kind: .remote, latency: .zero)
        } else {
            connection = try await ServerConnector(client: session.client).connect(to: server)
        }
        return PlexServerAPI(connection: connection, accountToken: session.token, client: session.client)
    }

    func record(_ api: PlexServerAPI, _ request: PlexRequest, as name: String) async throws {
        guard LiveSession.recording else { return }
        try LiveSession.record(try await api.http.data(for: request), as: "server/\(name)")
    }

    @Test func connectsAndWalksTheLibrary() async throws {
        let api = try await backend()
        try await record(api, PlexRequest(baseURL: api.connection.baseURL, path: "identity"), as: "identity.json")

        let libraries = try await api.libraries()
        #expect(!libraries.isEmpty)
        try await record(api, PlexServerAPI.Endpoint.sections(api), as: "sections.json")

        // Movies: first page, then the first movie's detail.
        if let movies = libraries.first(where: { $0.type == .movie }) {
            let page = PlexServerAPI.Endpoint.items(api, library: movies, type: .movie, updatedSince: nil, start: 0, size: 2)
            try await record(api, page, as: "movies-page.json")
            let first = try #require(try await firstPage(api, movies))
            #expect(first.externalIDs.contains { $0.provider == .imdb }, "includeGuids=1 should add catalogue IDs to listings")
            let detail = try await api.item(first.id)
            #expect(detail.item.id == first.id)
            #expect(!(detail.item.media.first?.parts.first?.streams.isEmpty ?? true), "detail should include streams")
            try await record(api, PlexServerAPI.Endpoint.metadata(api, ratingKey: first.id.key, extras: true), as: "movie-detail.json")
            try await checkMediaURLs(api, detail)
        }

        // Shows: show → seasons → episodes → episode detail.
        if let shows = libraries.first(where: { $0.type == .show }) {
            try await record(api, PlexServerAPI.Endpoint.items(api, library: shows, type: .show, updatedSince: nil, start: 0, size: 2),
                             as: "shows-page.json")
            let show = try #require(try await firstPage(api, shows))
            let seasons = try await api.children(of: show.id)
            #expect(seasons.allSatisfy { $0.type == .season })
            try await record(api, PlexServerAPI.Endpoint.children(api, ratingKey: show.id.key), as: "show-children.json")
            let season = try #require(seasons.first)
            let episodes = try await api.children(of: season.id)
            #expect(episodes.allSatisfy { $0.type == .episode })
            try await record(api, PlexServerAPI.Endpoint.children(api, ratingKey: season.id.key), as: "season-children.json")
            if let episode = episodes.first {
                _ = try await api.item(episode.id)
                try await record(api, PlexServerAPI.Endpoint.metadata(api, ratingKey: episode.id.key, extras: true), as: "episode-detail.json")
            }
        }
    }

    /// Small pages force several requests; the total must match one big page.
    @Test func pagingReturnsEveryItemOnce() async throws {
        let api = try await backend()
        let library = try #require(try await api.libraries().first { $0.type == .movie || $0.type == .show })
        let small = PlexServerAPI(connection: api.connection, token: api.token, client: session.client, pageSize: 10)
        var paged: [ItemID] = []
        for try await page in small.items(in: library) { paged += page.map(\.id) }
        var whole: [ItemID] = []
        for try await page in api.items(in: library) { whole += page.map(\.id) }
        #expect(paged.count == whole.count)
        #expect(Set(paged).count == paged.count, "no duplicates across pages")
    }

    @Test func futureUpdatedSinceReturnsNothing() async throws {
        let api = try await backend()
        let library = try #require(try await api.libraries().first { $0.type == .movie || $0.type == .show })
        var count = 0
        for try await page in api.items(in: library, updatedSince: Date().addingTimeInterval(86_400 * 365)) { count += page.count }
        #expect(count == 0, "the updatedAt filter must be applied, not ignored")
    }

    /// An artist's page lists every album that names them as its artist. Plex's own `children`
    /// for an artist leaves some out (none at all for some artists), so the page went blank.
    @Test func artistChildrenAreEveryAlbumOfTheArtist() async throws {
        let api = try await backend()
        guard let music = try await api.libraries().first(where: { $0.type == .artist }) else { return }
        var artists: [MediaItem] = [], albums: [MediaItem] = []
        for try await page in api.items(in: music) { artists += page }
        for try await page in api.items(in: music, type: .album, updatedSince: nil) { albums += page }
        for artist in artists {
            let children = try await api.children(of: artist.id)
            #expect(Set(children.map(\.id)) == Set(albums.filter { $0.parentID == artist.id }.map(\.id)), "\(artist.title)")
            #expect(children.allSatisfy { $0.type == .album })
        }
    }

    /// Listing HDR (from Plex's filters) agrees with what item detail says, and counts match listings.
    @Test func listingDynamicRangeAndCount() async throws {
        let api = try await backend()
        let movies = try #require(try await api.libraries().first { $0.type == .movie })
        var items: [MediaItem] = []
        for try await page in api.items(in: movies) { items += page }
        #expect(try await api.itemCount(in: movies, type: nil) == items.count)
        let hdr = items.filter { $0.media.contains { $0.dynamicRange?.isHDR == true } }
        let sdr = items.filter { $0.media.allSatisfy { $0.dynamicRange == .sdr } }
        for item in [hdr.first, sdr.first].compactMap(\.self) {
            let detail = try await api.item(item.id)
            let listed = item.media.first?.dynamicRange
            let exact = detail.item.media.first?.dynamicRange
            if case .dolbyVision = exact { #expect(listed == .dolbyVision(profile: nil)) } else { #expect(listed == exact) }
        }
    }

    /// RECORD=1 PLEX_RECORD_ITEMS="dv-p8=3064,episode-intro=3903" saves those items' detail as
    /// Fixtures/plex/server/detail-<name>.json.
    @Test(.enabled(if: LiveSession.recording && ProcessInfo.processInfo.environment["PLEX_RECORD_ITEMS"] != nil))
    func recordSelectedItems() async throws {
        let api = try await backend()
        let pairs = (ProcessInfo.processInfo.environment["PLEX_RECORD_ITEMS"] ?? "").split(separator: ",")
        for pair in pairs {
            let parts = pair.split(separator: "=").map(String.init)
            guard parts.count == 2 else { continue }
            _ = try await api.item(ItemID(serverID: api.serverID, key: parts[1]))
            try await record(api, PlexServerAPI.Endpoint.metadata(api, ratingKey: parts[1], extras: true), as: "detail-\(parts[0]).json")
        }
    }

    func firstPage(_ api: PlexServerAPI, _ library: Library) async throws -> MediaItem? {
        for try await page in api.items(in: library) { return page.first }
        return nil
    }

    func checkMediaURLs(_ api: PlexServerAPI, _ detail: MediaItemDetail) async throws {
        if let thumb = detail.item.primaryImage, let url = api.imageURL(for: thumb, width: 200, height: 300) {
            let (_, response) = try await URLSession.shared.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect(response.mimeType?.hasPrefix("image/") == true)
        }
        if let part = detail.item.media.first?.parts.first {
            let source = try await api.playbackSource(for: part)
            var request = URLRequest(url: source.url)
            request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 206)
            #expect(data.count == 1024)
        }
    }
}
