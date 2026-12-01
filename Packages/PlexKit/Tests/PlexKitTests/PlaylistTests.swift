import Foundation
import MediaCore
import Testing
@testable import PlexKit

@Suite struct PlaylistRequestTests {
    let api = PlexServerAPI.stub()
    typealias Endpoint = PlexPlaylistAPI.Endpoint

    func url(_ request: PlexRequest) -> String {
        request.urlRequest(client: PlexFixtures.client).url?.absoluteString ?? ""
    }

    @Test func listAndItems() {
        #expect(url(Endpoint.list(api)) == "https://pms.test:32400/playlists")
        #expect(url(Endpoint.items(api, playlist: "4218", start: 200, size: 200)) ==
                "https://pms.test:32400/playlists/4218/items?X-Plex-Container-Start=200&X-Plex-Container-Size=200")
    }

    @Test func createWithItemsAndEmpty() {
        let create = Endpoint.create(api, title: "Road Trip", kind: .audio, keys: ["4207", "4209"])
        #expect(create.method == .post)
        #expect(url(create) == "https://pms.test:32400/playlists?type=audio&title=Road%20Trip&smart=0&uri=server://machine-1/com.plexapp.plugins.library/library/metadata/4207,4209")
        // No items: the library root (Plex answers 400 without a uri).
        #expect(queryValue(create.url, "uri") == "server://machine-1/com.plexapp.plugins.library/library/metadata/4207,4209")
        #expect(queryValue(Endpoint.create(api, title: "Empty", kind: .video, keys: []).url, "uri") == "server://machine-1/com.plexapp.plugins.library")
    }

    @Test func titlesWithReservedCharactersSurvive() {
        let create = Endpoint.create(api, title: "Rock & Roll + Blues? 100%", kind: .audio, keys: [])
        #expect(queryValue(create.urlRequest(client: PlexFixtures.client).url, "title") == "Rock & Roll + Blues? 100%")
    }

    @Test func addMoveRemoveClear() {
        let add = Endpoint.add(api, playlist: "10", keys: ["1"])
        #expect(add.method == .put)
        #expect(url(add) == "https://pms.test:32400/playlists/10/items?uri=server://machine-1/com.plexapp.plugins.library/library/metadata/1")

        let move = Endpoint.move(api, playlist: "10", entry: "993", after: "989")
        #expect(move.method == .put)
        #expect(url(move) == "https://pms.test:32400/playlists/10/items/993/move?after=989")
        // To the start: no `after` at all (after=0 is silently ignored by Plex).
        #expect(url(Endpoint.move(api, playlist: "10", entry: "991", after: nil)) == "https://pms.test:32400/playlists/10/items/991/move")

        let remove = Endpoint.removeEntry(api, playlist: "10", entry: "990")
        #expect(remove.method == .delete)
        #expect(url(remove) == "https://pms.test:32400/playlists/10/items/990")
        #expect(url(Endpoint.clear(api, playlist: "10")) == "https://pms.test:32400/playlists/10/items")
        #expect(Endpoint.clear(api, playlist: "10").method == .delete)
    }

    @Test func updateSendsOnlyWhatChanged() {
        #expect(url(Endpoint.update(api, playlist: "10", title: "New", summary: nil)) == "https://pms.test:32400/playlists/10?title=New")
        #expect(url(Endpoint.update(api, playlist: "10", title: nil, summary: "")) == "https://pms.test:32400/playlists/10?summary=")
        #expect(Endpoint.update(api, playlist: "10", title: "New", summary: nil).method == .put)
    }

    @Test func uploadAndDelete() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        let upload = Endpoint.upload(api, playlist: "10", image: png).urlRequest(client: PlexFixtures.client)
        #expect(upload.httpMethod == "POST")
        #expect(upload.url?.absoluteString == "https://pms.test:32400/library/metadata/10/posters")
        #expect(upload.httpBody == png)
        #expect(upload.value(forHTTPHeaderField: "Content-Type") == "image/png")
        #expect(upload.value(forHTTPHeaderField: "X-Plex-Token") == "server-token")
        #expect(Endpoint.upload(api, playlist: "10", image: Data([0xFF, 0xD8])).headers["Content-Type"] == "image/jpeg")

        let delete = Endpoint.delete(api, playlist: "10")
        #expect(delete.method == .delete)
        #expect(url(delete) == "https://pms.test:32400/playlists/10")
    }

    @Test func largeAddsAreSplit() {
        let items = (1...250).map { MediaItem(id: ItemID(serverID: "machine-1", key: String($0)), type: .track, title: "T") }
        let chunks = PlexPlaylistAPI.chunks(of: items)
        #expect(chunks.map(\.count) == [100, 100, 50])
        #expect(chunks.flatMap { $0 } == items.map(\.id.key))
    }
}

/// Behaviour against a stubbed server, with response bodies shaped like the recorded ones.
@Suite struct PlaylistBehaviourTests {
    static func playlistJSON(key: String = "10", title: String = "Mix", smart: String = "false", type: String = "audio",
                             leafCount: Int = 2, thumb: String? = nil) -> String {
        let thumbJSON = thumb.map { #","thumb":"\#($0)""# } ?? ""
        return #"{"ratingKey":"\#(key)","key":"/playlists/\#(key)/items","type":"playlist","title":"\#(title)","summary":"","smart":\#(smart),"playlistType":"\#(type)","composite":"/playlists/\#(key)/composite/1796076859","duration":633000,"leafCount":\#(leafCount),"addedAt":1796076859,"updatedAt":1796076859\#(thumbJSON)}"#
    }

    static func container(_ playlists: [String], extra: String = "") -> StubURLProtocol.Reply {
        .json(status: 200, body: Data(#"{"MediaContainer":{"size":\#(playlists.count)\#(extra),"Metadata":[\#(playlists.joined(separator: ","))]}}"#.utf8))
    }

    static func entriesPage(_ entries: [(item: String, entry: Int?)], total: Int) -> StubURLProtocol.Reply {
        let items = entries.map { entry in
            let id = entry.entry.map { #","playlistItemID":\#($0)"# } ?? ""
            return #"{"ratingKey":"\#(entry.item)","type":"track","title":"Song \#(entry.item)","parentRatingKey":"4206","Media":[{"id":1,"Part":[{"id":1,"key":"/library/parts/1/file.flac"}]}]\#(id)}"#
        }
        return .json(status: 200, body: Data(#"{"MediaContainer":{"size":\#(entries.count),"totalSize":\#(total),"Metadata":[\#(items.joined(separator: ","))]}}"#.utf8))
    }

    static let empty = StubURLProtocol.Reply.json(status: 200, body: Data())

    static func api(_ server: StubServer, pageSize: Int = 200) -> PlexPlaylistAPI {
        PlexPlaylistAPI(server: .stub(baseURL: server.baseURL, session: server.session, pageSize: pageSize))
    }

    static func playlist(key: String = "10", smart: Bool = false, kind: Playlist.Kind = .audio) -> Playlist {
        Playlist(id: PlaylistID(serverID: "machine-1", key: key), title: "Mix", kind: kind, isSmart: smart, itemCount: 2)
    }

    static func track(_ key: String, server: String = "machine-1") -> MediaItem {
        MediaItem(id: ItemID(serverID: server, key: key), type: .track, title: "T")
    }

    @Test func decodesPlaylists() async throws {
        let server = StubServer { _ in
            Self.container([Self.playlistJSON(), Self.playlistJSON(key: "11", title: "Best", smart: "1", type: "video", thumb: "/library/metadata/11/thumb/5")])
        }
        let playlists = try await Self.api(server).playlists()
        #expect(playlists.count == 2)
        let mix = try #require(playlists.first)
        #expect(mix.id == PlaylistID(serverID: "machine-1", key: "10"))
        #expect(mix.kind == .audio && !mix.isSmart && mix.itemCount == 2)
        #expect(mix.duration == 633)
        #expect(mix.summary == nil)
        #expect(mix.image == ImageRef(rawValue: "/playlists/10/composite/1796076859"))
        #expect(!mix.hasCustomImage)
        #expect(mix.updatedAt == Date(timeIntervalSince1970: 1_796_076_859))
        let best = playlists[1]
        #expect(best.isSmart && best.kind == .video)
        #expect(best.image == ImageRef(rawValue: "/library/metadata/11/thumb/5") && best.hasCustomImage)
    }

    /// `GET /playlists/{id}` marks the playlist changed on Plex, so one playlist comes from the list.
    @Test func onePlaylistComesFromTheList() async throws {
        let server = StubServer { _ in Self.container([Self.playlistJSON(key: "10"), Self.playlistJSON(key: "11")]) }
        let api = Self.api(server)
        #expect(try await api.playlist(PlaylistID(serverID: "machine-1", key: "11")).id.key == "11")
        await #expect(throws: MediaError.notFound) { try await api.playlist(PlaylistID(serverID: "machine-1", key: "99")) }
        #expect(server.requests.allSatisfy { $0.url?.path == "/playlists" })
    }

    @Test func entriesPageAndKeepTheirEntryIDs() async throws {
        let server = StubServer { request in
            queryValue(request.url, "X-Plex-Container-Start") == "0"
                ? Self.entriesPage([("4207", 989), ("4209", 990)], total: 3)
                : Self.entriesPage([("4207", 995)], total: 3)
        }
        var entries: [PlaylistEntry] = []
        for try await page in Self.api(server, pageSize: 2).entries(of: Self.playlist().id) { entries += page }
        #expect(entries.map(\.id.rawValue) == ["989", "990", "995"])
        // The same song twice is two entries.
        #expect(entries.map(\.item.id.key) == ["4207", "4209", "4207"])
        #expect(entries.first?.item.media.first?.parts.first?.key == "/library/parts/1/file.flac")
        #expect(server.requests.count == 2)
    }

    @Test func smartEntriesGetStableNonNumericIDs() async throws {
        let server = StubServer { _ in Self.entriesPage([("1", nil), ("2", nil), ("1", nil)], total: 3) }
        var entries: [PlaylistEntry] = []
        for try await page in Self.api(server).entries(of: Self.playlist(smart: true).id) { entries += page }
        #expect(entries.map(\.id.rawValue) == ["item-1", "item-2", "item-1-1"])
        #expect(Set(entries.map(\.id)).count == 3)
    }

    @Test func addReportsCountsAcrossRequests() async throws {
        let server = StubServer { _ in
            Self.container([Self.playlistJSON(leafCount: 150)], extra: #","leafCountAdded":40,"leafCountRequested":50"#)
        }
        let items = (1...150).map { Self.track(String($0)) }
        let result = try await Self.api(server).add(items, to: Self.playlist())
        #expect(server.requests.count == 2)
        #expect(result.requested == 100 && result.added == 80 && result.skipped == 20)
        #expect(result.playlist.itemCount == 150)
        #expect(server.requests.allSatisfy { $0.httpMethod == "PUT" })
    }

    @Test func refusedEditsSendNothing() async throws {
        let server = StubServer { _ in Self.empty }
        let api = Self.api(server)
        await #expect(throws: PlaylistRejection.smartPlaylist) { try await api.add([Self.track("1")], to: Self.playlist(smart: true)) }
        await #expect(throws: PlaylistRejection.wrongKind(.track)) { try await api.add([Self.track("1")], to: Self.playlist(kind: .video)) }
        await #expect(throws: PlaylistRejection.otherServer) { try await api.add([Self.track("1", server: "other")], to: Self.playlist()) }
        await #expect(throws: PlaylistRejection.noItems) { try await api.add([], to: Self.playlist()) }
        await #expect(throws: PlaylistRejection.smartPlaylist) {
            try await api.move(PlaylistEntryID(rawValue: "item-1"), after: nil, in: Self.playlist(smart: true))
        }
        await #expect(throws: PlaylistRejection.smartPlaylist) { try await api.remove([PlaylistEntryID(rawValue: "1")], from: Self.playlist(smart: true)) }
        await #expect(throws: PlaylistRejection.smartPlaylist) { try await api.removeAll(from: Self.playlist(smart: true)) }
        await #expect(throws: PlaylistRejection.emptyTitle) { try await api.create(title: "  \n", kind: .audio, items: []) }
        await #expect(throws: PlaylistRejection.wrongKind(.track)) { try await api.create(title: "Films", kind: .video, items: [Self.track("1")]) }
        await #expect(throws: MediaError.unsupported) { try await api.create(title: "Photos", kind: .photo, items: []) }
        await #expect(throws: PlaylistRejection.emptyTitle) { try await api.update(Self.playlist().id, title: " ", summary: nil) }
        #expect(server.requests.isEmpty)
    }

    @Test func createTrimsTheTitleAndReturnsThePlaylist() async throws {
        let server = StubServer { _ in Self.container([Self.playlistJSON(title: "Road Trip", leafCount: 1)]) }
        let playlist = try await Self.api(server).create(title: "  Road Trip ", kind: .audio, items: [Self.track("4207")])
        #expect(playlist.title == "Road Trip" && playlist.itemCount == 1)
        #expect(server.requests.count == 1)
        #expect(queryValue(server.requests.first?.url, "title") == "Road Trip")
        #expect(server.requests.first?.httpMethod == "POST")
    }

    @Test func createBeyondOneRequestAddsTheRest() async throws {
        let server = StubServer { request in
            request.httpMethod == "POST"
                ? Self.container([Self.playlistJSON(leafCount: 100)])
                : Self.container([Self.playlistJSON(leafCount: 120)], extra: #","leafCountAdded":20,"leafCountRequested":20"#)
        }
        let playlist = try await Self.api(server).create(title: "Big", kind: .audio, items: (1...120).map { Self.track(String($0)) })
        #expect(server.requests.map(\.httpMethod) == ["POST", "PUT"])
        #expect(playlist.itemCount == 120)
        #expect(queryValue(server.requests.last?.url, "uri")?.hasSuffix("/metadata/101,102,103,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120") == true)
    }

    @Test func removingAnEntryAlreadyGoneCarriesOn() async throws {
        let server = StubServer { request in
            request.url?.lastPathComponent == "990" ? .json(status: 404, body: Data()) : Self.empty
        }
        let ids = ["989", "990", "991"].map(PlaylistEntryID.init(rawValue:))
        try await Self.api(server).remove(ids, from: Self.playlist())
        #expect(server.requests.compactMap { $0.url?.lastPathComponent } == ["989", "990", "991"])
        #expect(server.requests.allSatisfy { $0.httpMethod == "DELETE" })
    }

    @Test func otherFailuresStopARemove() async throws {
        let server = StubServer { _ in .json(status: 500, body: Data()) }
        await #expect(throws: MediaError.http(status: 500)) {
            try await Self.api(server).remove([PlaylistEntryID(rawValue: "1"), PlaylistEntryID(rawValue: "2")], from: Self.playlist())
        }
        #expect(server.requests.count == 1)
    }

    @Test func movingAfterItselfIsANoOp() async throws {
        let server = StubServer { _ in Self.empty }
        let entry = PlaylistEntryID(rawValue: "5")
        try await Self.api(server).move(entry, after: entry, in: Self.playlist())
        #expect(server.requests.isEmpty)
    }

    @Test func updateRereadsFromTheList() async throws {
        let server = StubServer { request in
            request.httpMethod == "PUT" ? Self.empty : Self.container([Self.playlistJSON(title: "Renamed")])
        }
        let playlist = try await Self.api(server).update(Self.playlist().id, title: "Renamed", summary: nil)
        #expect(playlist.title == "Renamed")
        #expect(server.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } == ["PUT /playlists/10", "GET /playlists"])
    }

    @Test func goneMapsToNotFound() async throws {
        let server = StubServer { _ in .json(status: 404, body: Data()) }
        await #expect(throws: MediaError.notFound) { try await Self.api(server).delete(Self.playlist().id) }
    }

    @Test func serverHandsOutItsPlaylists() {
        let backend: any MediaServerBackend = PlexServerAPI.stub()
        #expect(backend.playlists?.capabilities.allowsDuplicateItems == false)
        #expect(backend.playlists?.capabilities.creatableKinds == [.audio, .video])
    }
}
