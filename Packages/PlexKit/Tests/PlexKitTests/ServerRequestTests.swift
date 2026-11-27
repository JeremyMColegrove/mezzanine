import Foundation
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
        #expect(url(request) == "https://pms.test:32400/library/sections/2/all?type=1&X-Plex-Container-Start=400&X-Plex-Container-Size=200")
    }

    /// Plex ignores unknown filter names silently, so pin the exact encoding (verified on a real server).
    @Test func updatedSinceFilterEncoding() {
        let since = Date(timeIntervalSince1970: 1_790_406_149)
        let request = PlexServerAPI.Endpoint.items(api, library: .movies, type: .episode, updatedSince: since, start: 0, size: 50)
        #expect(url(request).contains("type=4&updatedAt%3E=1790406149&"))
    }

    @Test func detailAsksForMarkersAndChapters() {
        #expect(url(PlexServerAPI.Endpoint.metadata(api, ratingKey: "3688")) ==
                "https://pms.test:32400/library/metadata/3688?includeMarkers=1&includeChapters=1")
    }

    @Test func children() {
        #expect(url(PlexServerAPI.Endpoint.children(api, ratingKey: "3847")) == "https://pms.test:32400/library/metadata/3847/children")
    }

    @Test func timelineUsesMilliseconds() {
        let event = TimelineEvent(item: ItemID(serverID: "machine-1", ratingKey: "3688"), state: .paused, time: 61.5, duration: 10571.582)
        let request = PlexServerAPI.Endpoint.timeline(api, event: event)
        #expect(url(request) == "https://pms.test:32400/:/timeline?ratingKey=3688&key=/library/metadata/3688&state=paused&time=61500&duration=10571582")
    }

    @Test func scrobbleAndUnscrobble() {
        #expect(url(PlexServerAPI.Endpoint.scrobble(api, ratingKey: "9", watched: true)) ==
                "https://pms.test:32400/:/scrobble?key=9&identifier=com.plexapp.plugins.library")
        #expect(url(PlexServerAPI.Endpoint.scrobble(api, ratingKey: "9", watched: false)) ==
                "https://pms.test:32400/:/unscrobble?key=9&identifier=com.plexapp.plugins.library")
    }

    @Test func imageURLForServerPathIncludesToken() throws {
        let url = try #require(api.imageURL(for: "/library/metadata/3688/thumb/1790406149", width: 300, height: 450))
        #expect(url.path == "/photo/:/transcode")
        #expect(queryValue(url, "url") == "/library/metadata/3688/thumb/1790406149")
        #expect(queryValue(url, "width") == "300")
        #expect(queryValue(url, "height") == "450")
        #expect(queryValue(url, "X-Plex-Token") == "server-token")
    }

    @Test func absoluteImageURLIsUnchangedAndNeverGetsTheToken() throws {
        let external = "https://metadata-static.plex.tv/b/people/abc.jpg"
        let url = try #require(api.imageURL(for: external, width: 100, height: 100))
        #expect(url.absoluteString == external)
    }

    @Test func directPlayAndSubtitleURLs() {
        var part = MediaPart(id: 1, key: "/library/parts/5669/1790382169/file.mkv")
        part.container = "mkv"
        #expect(api.directPlayURL(for: part)?.absoluteString ==
                "https://pms.test:32400/library/parts/5669/1790382169/file.mkv?X-Plex-Token=server-token")
        var sidecar = MediaStream(id: 2, kind: .subtitle)
        sidecar.key = "/library/streams/24332"
        #expect(api.subtitleURL(for: sidecar)?.absoluteString == "https://pms.test:32400/library/streams/24332?X-Plex-Token=server-token")
        #expect(api.subtitleURL(for: MediaStream(id: 3, kind: .subtitle)) == nil, "embedded streams have no download URL")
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
