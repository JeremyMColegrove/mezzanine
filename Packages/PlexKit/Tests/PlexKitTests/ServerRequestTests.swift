import Foundation
import MediaCore
import Testing
@testable import PlexKit

@Suite struct ServerRequestTests {
    let api = PlexServerAPI.stub()

    func url(_ request: PlexRequest) -> String {
        request.urlRequest(client: PlexFixtures.client).url?.absoluteString ?? ""
    }

    @Test func serverRequestsCarryTokenHeaderAndClientHeaders() {
        let request = PlexServerAPI.Endpoint.sections(api).urlRequest(client: PlexFixtures.client)
        #expect(request.url?.absoluteString == "https://pms.test:32400/library/sections")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == "server-token")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "test-client-id")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test func itemsPageQuery() {
        let request = PlexServerAPI.Endpoint.items(api, library: .movies, type: .movie, updatedSince: nil, start: 400, size: 200)
        #expect(url(request) == "https://pms.test:32400/library/sections/2/all?type=1&includeGuids=1&X-Plex-Container-Start=400&X-Plex-Container-Size=200")
    }

    /// Plex ignores unknown filter names silently, so pin the exact encoding (verified on a real server).
    @Test func updatedSinceFilterEncoding() {
        let since = Date(timeIntervalSince1970: 1_790_406_149)
        let request = PlexServerAPI.Endpoint.items(api, library: .movies, type: .episode, updatedSince: since, start: 0, size: 50)
        #expect(url(request).contains("type=4&includeGuids=1&updatedAt%3E=1790406149&"))
        let viewed = PlexServerAPI.Endpoint.changedSince(.lastViewedAt, since)
        #expect(viewed == [URLQueryItem(name: "lastViewedAt>", value: "1790406149")])
    }

    @Test func detailAsksForMarkersAndChapters() {
        #expect(url(PlexServerAPI.Endpoint.metadata(api, ratingKey: "3688")) ==
                "https://pms.test:32400/library/metadata/3688?includeMarkers=1&includeChapters=1")
        #expect(url(PlexServerAPI.Endpoint.metadata(api, ratingKey: "3688", extras: true)) ==
                "https://pms.test:32400/library/metadata/3688?includeMarkers=1&includeChapters=1&includeExtras=1&includeReviews=1")
    }

    @Test func artistAlbums() {
        #expect(url(PlexServerAPI.Endpoint.artistAlbums(api, section: 1, artistKey: "61"))
                == "https://pms.test:32400/library/sections/1/all?type=9&artist.id=61&includeGuids=1")
    }

    @Test func children() {
        #expect(url(PlexServerAPI.Endpoint.children(api, ratingKey: "3847")) == "https://pms.test:32400/library/metadata/3847/children?includeGuids=1")
    }

    @Test func timelineUsesMilliseconds() {
        let progress = PlaybackProgress(item: ItemID(serverID: "machine-1", key: "3688"), state: .paused, position: 61.5, duration: 10571.582)
        let request = PlexServerAPI.Endpoint.timeline(api, progress: progress)
        #expect(url(request) == "https://pms.test:32400/:/timeline?ratingKey=3688&key=/library/metadata/3688&state=paused&time=61500&duration=10571582")
    }

    @Test func scrobbleAndUnscrobble() {
        #expect(url(PlexServerAPI.Endpoint.scrobble(api, ratingKey: "9", watched: true)) ==
                "https://pms.test:32400/:/scrobble?key=9&identifier=com.plexapp.plugins.library")
        #expect(url(PlexServerAPI.Endpoint.scrobble(api, ratingKey: "9", watched: false)) ==
                "https://pms.test:32400/:/unscrobble?key=9&identifier=com.plexapp.plugins.library")
    }

    @Test func imageURLForServerPathIncludesToken() throws {
        let url = try #require(api.imageURL(for: ImageRef(rawValue: "/library/metadata/3688/thumb/1790406149"), width: 300, height: 450))
        #expect(url.path == "/photo/:/transcode")
        #expect(queryValue(url, "url") == "/library/metadata/3688/thumb/1790406149")
        #expect(queryValue(url, "width") == "300")
        #expect(queryValue(url, "height") == "450")
        #expect(queryValue(url, "X-Plex-Token") == "server-token")
    }

    @Test func absoluteImageURLIsUnchangedAndNeverGetsTheToken() throws {
        let external = "https://metadata-static.plex.tv/b/people/abc.jpg"
        let url = try #require(api.imageURL(for: ImageRef(rawValue: external), width: 100, height: 100))
        #expect(url.absoluteString == external)
    }

    @Test func subtitleURLs() {
        var sidecar = MediaStream(id: "2", kind: .subtitle)
        sidecar.key = "/library/streams/24332"
        #expect(api.subtitleURL(for: sidecar)?.absoluteString == "https://pms.test:32400/library/streams/24332?X-Plex-Token=server-token")
        #expect(api.subtitleURL(for: MediaStream(id: "3", kind: .subtitle)) == nil, "embedded streams have no download URL")
    }

    @Test func sharedServerUsesItsOwnToken() {
        let connection = ServerConnection(server: .stub(token: "shared-token"), baseURL: URL(string: "https://x.test")!, kind: .remote, latency: .zero)
        let api = PlexServerAPI(connection: connection, accountToken: "account-token", client: PlexFixtures.client)
        #expect(api.token == "shared-token")
        let fallback = PlexServerAPI(connection: ServerConnection(server: .stub(token: nil), baseURL: URL(string: "https://x.test")!, kind: .remote, latency: .zero),
                                     accountToken: "account-token", client: PlexFixtures.client)
        #expect(fallback.token == "account-token")
    }
}

/// A server behind a reverse proxy at a sub-path keeps that path in every URL.
@Suite struct BasePathTests {
    let api = PlexServerAPI.stub(baseURL: URL(string: "https://example.test/plex")!)

    @Test func requestsKeepTheBasePath() {
        #expect(PlexServerAPI.Endpoint.sections(api).url.absoluteString == "https://example.test/plex/library/sections")
    }

    @Test func playerAndImageURLsKeepTheBasePath() throws {
        #expect(api.url(path: "/library/parts/1/2/file.mkv", query: []).absoluteString ==
                "https://example.test/plex/library/parts/1/2/file.mkv?X-Plex-Token=server-token")
        let image = try #require(api.imageURL(for: ImageRef(rawValue: "/library/metadata/1/thumb/2"), width: 10, height: 10))
        #expect(image.path == "/plex/photo/:/transcode")
        var sidecar = MediaStream(id: "1", kind: .subtitle)
        sidecar.key = "/library/streams/9"
        #expect(api.subtitleURL(for: sidecar)?.absoluteString == "https://example.test/plex/library/streams/9?X-Plex-Token=server-token")
    }
}
