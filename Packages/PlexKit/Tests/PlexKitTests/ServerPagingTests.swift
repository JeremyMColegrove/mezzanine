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

    static func collect(_ api: PlexServerAPI) async throws -> [String] {
        var keys: [String] = []
        for try await page in api.items(in: .movies) { keys += page.map(\.id.key) }
        return keys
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
}
