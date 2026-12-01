import Foundation
import MediaCore
import os

/// Plex playlists, as the user whose token the server client holds. Every behaviour here was
/// verified on PMS 1.43.6 (docs/plex-api-notes.md, "Playlists").
struct PlexPlaylistAPI: PlaylistBackend {
    let server: PlexServerAPI

    /// Items per create/add request: each key goes in the URL.
    static let itemsPerRequest = 100

    private static let logger = Logger(subsystem: AppLog.subsystem, category: "PlexKit.Playlists")

    /// Plex skips an item already in the playlist (verified: `leafCountAdded` 0). Photo playlists
    /// exist but are untested, so the app doesn't create them.
    var capabilities: PlaylistCapabilities {
        PlaylistCapabilities(allowsDuplicateItems: false, canSetImage: true, creatableKinds: [.audio, .video])
    }

    private var http: PlexHTTPClient { server.http }
    private var serverID: String { server.serverID }

    // MARK: Reading

    func playlists() async throws -> [Playlist] {
        let response = try await http.decode(ContainerResponse<PlaylistContainer>.self, from: Endpoint.list(server), using: JSONDecoder())
        return (response.MediaContainer.Metadata ?? []).compactValues().map { $0.playlist(serverID: serverID) }
    }

    /// From the list, never `GET /playlists/{id}`: reading that one marks the playlist as changed
    /// (verified: it moves `updatedAt` and the composite URL every time).
    func playlist(_ id: PlaylistID) async throws -> Playlist {
        guard let playlist = try await playlists().first(where: { $0.id == id }) else { throw MediaError.notFound }
        return playlist
    }

    func entries(of id: PlaylistID) -> AsyncThrowingStream<[PlaylistEntry], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var start = 0
                    var smartIDs = SmartEntryIDs()
                    while true {
                        let request = Endpoint.items(server, playlist: id.key, start: start, size: server.pageSize)
                        let page = try await http.decode(ContainerResponse<MetadataContainer>.self, from: request,
                                                         using: JSONDecoder()).MediaContainer
                        let raw = page.Metadata ?? []
                        let entries = raw.compactValues().map { dto in
                            PlaylistEntry(id: dto.playlistItemID.map { PlaylistEntryID(rawValue: String($0)) } ?? smartIDs.next(for: dto.ratingKey),
                                          item: dto.item(serverID: serverID))
                        }
                        if entries.count < raw.count {
                            Self.logger.error("Skipped \(raw.count - entries.count) undecodable entries in playlist \(id.key, privacy: .public)")
                        }
                        if !entries.isEmpty { continuation.yield(entries) }
                        start += raw.count
                        if raw.isEmpty || (page.totalSize.map { start >= $0 } ?? (raw.count < server.pageSize)) { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Creating and adding

    func create(title: String, kind: Playlist.Kind, items: [MediaItem]) async throws -> Playlist {
        let title = try Self.validTitle(title)
        guard capabilities.creatableKinds.contains(kind) else { throw MediaError.unsupported }
        // Check every item before creating anything, as a stand-in playlist of that kind.
        let draft = Playlist(id: PlaylistID(serverID: serverID, key: ""), title: title, kind: kind, isSmart: false, itemCount: 0)
        if let rejection = items.lazy.compactMap(draft.rejection(for:)).first { throw rejection }

        let chunks = Self.chunks(of: items)
        let response = try await http.decode(ContainerResponse<PlaylistContainer>.self,
                                             from: Endpoint.create(server, title: title, kind: kind, keys: chunks.first ?? []),
                                             using: JSONDecoder()).MediaContainer
        guard var playlist = response.Metadata?.compactValues().first?.playlist(serverID: serverID) else {
            throw MediaError.decoding(underlying: "no playlist in create response")
        }
        // Over the URL budget: the rest go in as adds.
        for keys in chunks.dropFirst() {
            playlist = try await add(keys: keys, to: playlist).playlist
        }
        return playlist
    }

    func add(_ items: [MediaItem], to playlist: Playlist) async throws -> PlaylistAddResult {
        guard !items.isEmpty else { throw PlaylistRejection.noItems }
        if let rejection = items.lazy.compactMap(playlist.rejection(for:)).first { throw rejection }
        var result = PlaylistAddResult(playlist: playlist, requested: 0, added: 0)
        for keys in Self.chunks(of: items) {
            let step = try await add(keys: keys, to: result.playlist)
            result = PlaylistAddResult(playlist: step.playlist, requested: result.requested + step.requested, added: result.added + step.added)
        }
        return result
    }

    /// One request. Unknown keys don't fail: they count as neither requested nor added (verified).
    private func add(keys: [String], to playlist: Playlist) async throws -> PlaylistAddResult {
        let response = try await http.decode(ContainerResponse<PlaylistContainer>.self,
                                             from: Endpoint.add(server, playlist: playlist.id.key, keys: keys),
                                             using: JSONDecoder()).MediaContainer
        let updated: Playlist
        if let returned = response.Metadata?.compactValues().first?.playlist(serverID: serverID) {
            updated = returned
        } else {
            updated = try await self.playlist(playlist.id)
        }
        return PlaylistAddResult(playlist: updated, requested: response.leafCountRequested ?? 0, added: response.leafCountAdded ?? 0)
    }

    // MARK: Editing entries

    func move(_ entry: PlaylistEntryID, after: PlaylistEntryID?, in playlist: Playlist) async throws {
        guard playlist.contentsAreEditable else { throw PlaylistRejection.smartPlaylist }
        guard entry != after else { return }
        _ = try await http.data(for: Endpoint.move(server, playlist: playlist.id.key, entry: entry.rawValue, after: after?.rawValue))
    }

    func remove(_ entries: [PlaylistEntryID], from playlist: Playlist) async throws {
        guard playlist.contentsAreEditable else { throw PlaylistRejection.smartPlaylist }
        for entry in entries {
            do {
                _ = try await http.data(for: Endpoint.removeEntry(server, playlist: playlist.id.key, entry: entry.rawValue))
            } catch MediaError.notFound {
                // Already gone (removed elsewhere, or twice): the outcome is the same.
                continue
            }
        }
    }

    func removeAll(from playlist: Playlist) async throws {
        guard playlist.contentsAreEditable else { throw PlaylistRejection.smartPlaylist }
        _ = try await http.data(for: Endpoint.clear(server, playlist: playlist.id.key))
    }

    // MARK: The playlist itself

    func update(_ id: PlaylistID, title: String?, summary: String?) async throws -> Playlist {
        let title = try title.map(Self.validTitle)
        if title != nil || summary != nil {
            _ = try await http.data(for: Endpoint.update(server, playlist: id.key, title: title, summary: summary))
        }
        return try await playlist(id)
    }

    func setImage(_ imageData: Data, for id: PlaylistID) async throws {
        _ = try await http.data(for: Endpoint.upload(server, playlist: id.key, image: imageData))
    }

    func delete(_ id: PlaylistID) async throws {
        _ = try await http.data(for: Endpoint.delete(server, playlist: id.key))
    }

    // MARK: Helpers

    static func validTitle(_ title: String) throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlaylistRejection.emptyTitle }
        return trimmed
    }

    static func chunks(of items: [MediaItem]) -> [[String]] {
        let keys = items.map(\.id.key)
        return stride(from: 0, to: keys.count, by: itemsPerRequest).map { Array(keys[$0..<min($0 + itemsPerRequest, keys.count)]) }
    }

    /// Smart playlist entries have no `playlistItemID` (they can't be moved or removed), so they get
    /// IDs from their item, stable across fetches. Never numeric, so they can't name a real entry.
    struct SmartEntryIDs {
        private var seen: [String: Int] = [:]

        mutating func next(for ratingKey: String) -> PlaylistEntryID {
            let count = seen[ratingKey, default: 0]
            seen[ratingKey] = count + 1
            return PlaylistEntryID(rawValue: count == 0 ? "item-\(ratingKey)" : "item-\(ratingKey)-\(count)")
        }
    }

    // MARK: Requests

    enum Endpoint {
        static func request(_ api: PlexServerAPI, _ method: PlexRequest.Method, _ path: String, _ query: [URLQueryItem] = []) -> PlexRequest {
            var request = PlexServerAPI.Endpoint.request(api, path, query)
            request.method = method
            return request
        }

        /// Library items as Plex addresses them in playlist calls. With no keys, the library itself:
        /// how an empty playlist is created (verified; without `uri` Plex answers 400).
        static func itemsURI(_ api: PlexServerAPI, keys: [String]) -> String {
            let library = "server://\(api.serverID)/com.plexapp.plugins.library"
            return keys.isEmpty ? library : "\(library)/library/metadata/\(keys.joined(separator: ","))"
        }

        static func list(_ api: PlexServerAPI) -> PlexRequest {
            request(api, .get, "/playlists")
        }

        static func items(_ api: PlexServerAPI, playlist: String, start: Int, size: Int) -> PlexRequest {
            request(api, .get, "/playlists/\(playlist)/items", [
                URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
            ])
        }

        static func create(_ api: PlexServerAPI, title: String, kind: Playlist.Kind, keys: [String]) -> PlexRequest {
            request(api, .post, "/playlists", [
                URLQueryItem(name: "type", value: kind.rawValue),
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "smart", value: "0"),
                URLQueryItem(name: "uri", value: itemsURI(api, keys: keys)),
            ])
        }

        static func add(_ api: PlexServerAPI, playlist: String, keys: [String]) -> PlexRequest {
            request(api, .put, "/playlists/\(playlist)/items", [URLQueryItem(name: "uri", value: itemsURI(api, keys: keys))])
        }

        /// Without `after` Plex moves the entry first (verified; `after=0` is ignored, so never send it).
        static func move(_ api: PlexServerAPI, playlist: String, entry: String, after: String?) -> PlexRequest {
            request(api, .put, "/playlists/\(playlist)/items/\(entry)/move", after.map { [URLQueryItem(name: "after", value: $0)] } ?? [])
        }

        static func removeEntry(_ api: PlexServerAPI, playlist: String, entry: String) -> PlexRequest {
            request(api, .delete, "/playlists/\(playlist)/items/\(entry)")
        }

        static func clear(_ api: PlexServerAPI, playlist: String) -> PlexRequest {
            request(api, .delete, "/playlists/\(playlist)/items")
        }

        static func update(_ api: PlexServerAPI, playlist: String, title: String?, summary: String?) -> PlexRequest {
            var query: [URLQueryItem] = []
            if let title { query.append(URLQueryItem(name: "title", value: title)) }
            if let summary { query.append(URLQueryItem(name: "summary", value: summary)) }
            return request(api, .put, "/playlists/\(playlist)", query)
        }

        static func upload(_ api: PlexServerAPI, playlist: String, image: Data) -> PlexRequest {
            var request = request(api, .post, "/library/metadata/\(playlist)/posters")
            request.body = image
            request.headers["Content-Type"] = image.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            request.timeout = 60
            return request
        }

        static func delete(_ api: PlexServerAPI, playlist: String) -> PlexRequest {
            request(api, .delete, "/playlists/\(playlist)")
        }
    }
}

extension PlexServerAPI {
    var playlists: (any PlaylistBackend)? { PlexPlaylistAPI(server: self) }
}

// MARK: - DTOs

/// `/playlists`, and the create and add responses (which add the counts).
struct PlaylistContainer: Decodable {
    let size: Int?
    let leafCountAdded: Int?
    let leafCountRequested: Int?
    let Metadata: [Failable<PlaylistDTO>]?
}

struct PlaylistDTO: Decodable {
    let ratingKey: String
    let title: String?
    let summary: String?
    let smart: Bool?
    let playlistType: String?
    /// The server's mosaic of the first entries; its path ends in `updatedAt`.
    let composite: String?
    /// Only when the user set a picture.
    let thumb: String?
    let duration: Int?
    let leafCount: Int?
    let addedAt: Int?
    let updatedAt: Int?
    let viewCount: Int?
    let lastViewedAt: Int?

    private enum CodingKeys: String, CodingKey {
        case ratingKey, title, summary, smart, playlistType, composite, thumb, duration, leafCount, addedAt, updatedAt, viewCount, lastViewedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = try container.decode(String.self, forKey: .ratingKey)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        // `false` in JSON (verified); accept `0`/`1` too, as Plex sends for some flags.
        if let flag = try? container.decodeIfPresent(Bool.self, forKey: .smart) {
            smart = flag
        } else {
            smart = (try? container.decodeIfPresent(Int.self, forKey: .smart)).map { $0 != 0 }
        }
        playlistType = try container.decodeIfPresent(String.self, forKey: .playlistType)
        composite = try container.decodeIfPresent(String.self, forKey: .composite)
        thumb = try container.decodeIfPresent(String.self, forKey: .thumb)
        duration = try container.decodeIfPresent(Int.self, forKey: .duration)
        leafCount = try container.decodeIfPresent(Int.self, forKey: .leafCount)
        addedAt = try container.decodeIfPresent(Int.self, forKey: .addedAt)
        updatedAt = try container.decodeIfPresent(Int.self, forKey: .updatedAt)
        viewCount = try container.decodeIfPresent(Int.self, forKey: .viewCount)
        lastViewedAt = try container.decodeIfPresent(Int.self, forKey: .lastViewedAt)
    }

    func playlist(serverID: String) -> Playlist {
        let custom = thumb.flatMap { $0.isEmpty ? nil : ImageRef(rawValue: $0) }
        return Playlist(
            id: PlaylistID(serverID: serverID, key: ratingKey),
            title: title ?? "Untitled",
            summary: summary.flatMap { $0.isEmpty ? nil : $0 },
            kind: Playlist.Kind(rawValue: playlistType ?? "unknown"),
            isSmart: smart ?? false,
            itemCount: leafCount ?? 0,
            // Milliseconds here (the items listing's container says seconds: not used).
            duration: TimeInterval(plexMilliseconds: duration),
            image: custom ?? composite.flatMap { $0.isEmpty ? nil : ImageRef(rawValue: $0) },
            hasCustomImage: custom != nil,
            addedAt: Date(plexSeconds: addedAt),
            updatedAt: Date(plexSeconds: updatedAt),
            playCount: viewCount,
            lastPlayedAt: Date(plexSeconds: lastViewedAt)
        )
    }
}
