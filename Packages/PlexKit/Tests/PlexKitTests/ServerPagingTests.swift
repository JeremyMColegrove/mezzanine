import Foundation
import MediaCore
import Testing
@testable import PlexKit

@Suite struct ServerPagingTests {
    static func page(_ keys: [String], total: Int?, offset: Int) -> Data {
        let items = keys.map { #"{"ratingKey":"\#($0)","type":"movie","title":"T\#($0)"}"# }.joined(separator: ",")
        let totalJSON = total.map { #","totalSize":\#($0)"# } ?? ""
        return Data(#"{"MediaContainer":{"size":\#(keys.count),"offset":\#(offset)\#(totalJSON),"Metadata":[\#(items)]}}"#.utf8)
    }

    /// One listing, without the HDR filter listings `items(in:)` adds for video types.
    static func collect(_ api: PlexServerAPI) async throws -> [String] {
        var keys: [String] = []
        for try await page in api.pages(in: .movies, type: .movie, filters: []) { keys += page.map(\.id.key) }
        return keys
    }

    static func collectItems(_ api: PlexServerAPI, updatedSince: Date? = nil) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        for try await page in api.items(in: .movies, updatedSince: updatedSince) { items += page }
        return items
    }

    static func videoPage(_ keys: [String]) -> Data {
        let items = keys.map { #"{"ratingKey":"\#($0)","type":"movie","title":"T","Media":[{"id":\#($0),"videoCodec":"hevc","audioProfile":"dolby truehd + dolby atmos"}]}"# }
        return Data(#"{"MediaContainer":{"totalSize":\#(keys.count),"Metadata":[\#(items.joined(separator: ","))]}}"#.utf8)
    }

    @Test func followsTotalSizeAcrossPages() async throws {
        let all = (1...5).map(String.init)
        let server = StubServer { request in
            let start = Int(queryValue(request.url, "X-Plex-Container-Start") ?? "0") ?? 0
            let size = Int(queryValue(request.url, "X-Plex-Container-Size") ?? "0") ?? 0
            return .json(status: 200, body: Self.page(Array(all.dropFirst(start).prefix(size)), total: all.count, offset: start))
        }
        let keys = try await Self.collect(.stub(baseURL: server.baseURL, session: server.session, pageSize: 2))
        #expect(keys == all)
        #expect(server.requests.count == 3)
    }

    @Test func undecodableItemsStillAdvanceTheOffset() async throws {
        let server = StubServer { request in
            let start = queryValue(request.url, "X-Plex-Container-Start")
            let body = start == "0"
                ? #"{"MediaContainer":{"totalSize":3,"Metadata":[{"ratingKey":"1","type":"movie","title":"A"},{"broken":true}]}}"#
                : #"{"MediaContainer":{"totalSize":3,"Metadata":[{"ratingKey":"3","type":"movie","title":"C"}]}}"#
            return .json(status: 200, body: Data(body.utf8))
        }
        let keys = try await Self.collect(.stub(baseURL: server.baseURL, session: server.session, pageSize: 2))
        #expect(keys == ["1", "3"])
        #expect(queryValue(server.requests.last?.url, "X-Plex-Container-Start") == "2")
    }

    @Test func withoutTotalSizeAShortPageEnds() async throws {
        let server = StubServer { _ in .json(status: 200, body: Self.page(["1"], total: nil, offset: 0)) }
        #expect(try await Self.collect(.stub(baseURL: server.baseURL, session: server.session, pageSize: 2)) == ["1"])
    }

    @Test func emptyLibraryYieldsNothing() async throws {
        let server = StubServer { _ in .json(status: 200, body: Self.page([], total: 0, offset: 0)) }
        #expect(try await Self.collect(.stub(baseURL: server.baseURL, session: server.session)).isEmpty)
    }

    /// One server refusing us (e.g. a share was revoked) is not the account being signed out.
    @Test func revokedServerTokenIsAccessDeniedNotSignedOut() async {
        let server = StubServer { _ in .json(status: 401, body: Data()) }
        await #expect(throws: MediaError.serverAccessDenied) {
            try await Self.collect(.stub(baseURL: server.baseURL, session: server.session))
        }
    }

    @Test func missingItemIsNotFound() async {
        let server = StubServer { _ in .json(status: 200, body: Data(#"{"MediaContainer":{"size":0}}"#.utf8)) }
        let api = PlexServerAPI.stub(baseURL: server.baseURL, session: server.session)
        await #expect(throws: MediaError.notFound) { try await api.item(ItemID(serverID: "machine-1", key: "404")) }
    }

    /// Listings have no streams; HDR comes from Plex's dovi/hdr10plus/hdr filter listings.
    @Test func hdrFromFilterListingsAndAtmosFromAudioProfile() async throws {
        let server = StubServer { request in
            let keys: [String] = if queryValue(request.url, "dovi") == "1" { ["1"] }
                else if queryValue(request.url, "hdr10plus") == "1" { ["1", "2"] }
                else if queryValue(request.url, "hdr") == "1" { ["1", "2", "3"] }
                else { ["1", "2", "3", "4"] }
            return .json(status: 200, body: Self.videoPage(keys))
        }
        let items = try await Self.collectItems(.stub(baseURL: server.baseURL, session: server.session))
        #expect(items.map { $0.media.first?.dynamicRange } == [.dolbyVision(profile: nil), .hdr10Plus, .hdr10, .sdr])
        #expect(items.allSatisfy { $0.media.first?.isAtmos == true })
    }

    /// Watching doesn't change `updatedAt` (verified), so incremental listings also ask for
    /// `lastViewedAt>=`, and an item in both windows comes back once.
    @Test func incrementalListsUpdatedAndViewedOnce() async throws {
        let server = StubServer { request in
            let viewed = request.url?.query?.contains("lastViewedAt%3E=100") == true
            let updated = request.url?.query?.contains("updatedAt%3E=100") == true
            #expect(viewed != updated, "each listing filters on exactly one field")
            let flagged = ["dovi", "hdr10plus", "hdr"].contains { queryValue(request.url, $0) != nil }
            return .json(status: 200, body: Self.videoPage(flagged ? [] : (viewed ? ["2", "3"] : ["1", "2"])))
        }
        let items = try await Self.collectItems(.stub(baseURL: server.baseURL, session: server.session),
                                                updatedSince: Date(timeIntervalSince1970: 100))
        #expect(items.map(\.id.key) == ["1", "2", "3"])
    }

    @Test func itemCountAsksForAnEmptyPage() async throws {
        let server = StubServer { _ in .json(status: 200, body: Data(#"{"MediaContainer":{"size":0,"totalSize":994,"offset":0}}"#.utf8)) }
        let api = PlexServerAPI.stub(baseURL: server.baseURL, session: server.session)
        #expect(try await api.itemCount(in: .movies, type: .episode) == 994)
        #expect(queryValue(server.requests.first?.url, "X-Plex-Container-Size") == "0")
        #expect(queryValue(server.requests.first?.url, "type") == "4")
    }

    /// Music has no HDR filters to ask for.
    @Test func noHDRListingsForAudio() async throws {
        let server = StubServer { _ in .json(status: 200, body: Self.page(["1"], total: 1, offset: 0)) }
        let api = PlexServerAPI.stub(baseURL: server.baseURL, session: server.session)
        let music = Library(id: "1", serverID: "machine-1", title: "Music", type: .artist, updatedAt: nil)
        for try await _ in api.items(in: music, type: .track, updatedSince: nil) {}
        #expect(server.requests.count == 1)
    }
}
