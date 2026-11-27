import Foundation
import MediaCore
import os

/// Talks to one Plex Media Server over a chosen connection.
struct PlexServerAPI: MediaServerBackend {
    let connection: ServerConnection
    let http: PlexHTTPClient
    let token: String
    let pageSize: Int

    var serverID: String { connection.server.id }

    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlexKit.Server")

    /// - Parameter token: the server's own `accessToken` when it has one (always for shared
    ///   servers); otherwise the account token.
    init(connection: ServerConnection, token: String, client: ClientInfo, session: URLSession = .shared, pageSize: Int = 200) {
        self.connection = connection
        // A 401 from one server means that server refused us, not that the account is signed out.
        self.http = PlexHTTPClient(session: session, client: client, unauthorized: .serverAccessDenied)
        self.token = token
        self.pageSize = pageSize
    }

    /// Uses the server's own token, falling back to the account token.
    init(connection: ServerConnection, accountToken: String, client: ClientInfo, session: URLSession = .shared, pageSize: Int = 200) {
        self.init(connection: connection, token: connection.server.accessToken ?? accountToken, client: client,
                  session: session, pageSize: pageSize)
    }

    // MARK: Library

    func libraries() async throws -> [Library] {
        let response = try await http.decode(ContainerResponse<DirectoryContainer>.self,
                                             from: Endpoint.sections(self), using: JSONDecoder())
        return (response.MediaContainer.Directory ?? []).compactValues().map { $0.library(serverID: serverID) }
    }

    func items(in library: Library, type: ItemType?, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var start = 0
                    while true {
                        let request = Endpoint.items(self, library: library, type: type ?? library.type,
                                                     updatedSince: updatedSince, start: start, size: pageSize)
                        let page = try await http.decode(ContainerResponse<MetadataContainer>.self, from: request,
                                                         using: JSONDecoder()).MediaContainer
                        let raw = page.Metadata ?? []
                        let items = raw.compactValues().map { $0.item(serverID: serverID) }
                        if items.count < raw.count {
                            Self.logger.error("Skipped \(raw.count - items.count) undecodable items in library \(library.id, privacy: .public)")
                        }
                        if !items.isEmpty { continuation.yield(items) }
                        // Advance by what the server returned, including any items we couldn't decode.
                        start += raw.count
                        let finished = raw.isEmpty || (page.totalSize.map { start >= $0 } ?? (raw.count < pageSize))
                        if finished { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func item(_ id: ItemID) async throws -> MediaItemDetail {
        let response = try await http.decode(ContainerResponse<MetadataContainer>.self,
                                             from: Endpoint.metadata(self, ratingKey: id.key), using: JSONDecoder())
        guard let dto = (response.MediaContainer.Metadata ?? []).compactValues().first else { throw MediaError.notFound }
        return dto.detail(serverID: serverID)
    }

    func children(of id: ItemID) async throws -> [MediaItem] {
        let response = try await http.decode(ContainerResponse<MetadataContainer>.self,
                                             from: Endpoint.children(self, ratingKey: id.key), using: JSONDecoder())
        return (response.MediaContainer.Metadata ?? []).compactValues().map { $0.item(serverID: serverID) }
    }

    // MARK: URLs for players and image loaders (token in the query; never log these)

    /// Absolute URLs (cast photos hosted by plex.tv) are returned unchanged and never get the server token.
    func imageURL(for image: ImageRef, width: Int, height: Int) -> URL? {
        let path = image.rawValue
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return URL(string: path) }
        return url(path: "/photo/:/transcode", query: [
            URLQueryItem(name: "width", value: String(width)),
            URLQueryItem(name: "height", value: String(height)),
            URLQueryItem(name: "minSize", value: "1"),
            URLQueryItem(name: "upscale", value: "1"),
            URLQueryItem(name: "url", value: path),
        ])
    }

    /// Direct play. First asks for one byte, reading only the status, so a refusal becomes a typed
    /// error instead of a silent player failure, and a server that ignores `Range` can't make us
    /// download the whole file.
    func playbackSource(for part: MediaPart) async throws -> PlaybackSource {
        do {
            try await http.checkStatus(of: Endpoint.directPlayProbe(self, part: part))
        } catch let error as MediaError {
            throw Self.playbackError(error, over: connection.kind)
        }
        return PlaybackSource(url: url(path: part.key, query: []))
    }

    /// Plex refuses remote playback of personal media when neither the owner nor the viewer has the
    /// required subscription. NOT VERIFIED (the owner has Plex Pass, so it can't be reproduced): we
    /// assume the refusal is HTTP 403 on a non-local connection. Local playback is never affected.
    static func playbackError(_ error: MediaError, over kind: ServerConnection.Kind) -> MediaError {
        if error == .http(status: 403), kind != .local { return .remoteStreamingNotAllowed }
        return error
    }

    func subtitleURL(for stream: MediaStream) -> URL? {
        stream.key.map { url(path: $0, query: []) }
    }

    func url(path: String, query: [URLQueryItem]) -> URL {
        connection.baseURL.plexURL(path: path, query: query + [URLQueryItem(name: "X-Plex-Token", value: token)])
    }

    // MARK: Progress

    func reportProgress(_ progress: PlaybackProgress) async throws {
        _ = try await http.data(for: Endpoint.timeline(self, progress: progress))
    }

    func markWatched(_ id: ItemID, watched: Bool) async throws {
        _ = try await http.data(for: Endpoint.scrobble(self, ratingKey: id.key, watched: watched))
    }

    // MARK: Requests

    enum Endpoint {
        static func request(_ api: PlexServerAPI, _ path: String, _ query: [URLQueryItem] = []) -> PlexRequest {
            PlexRequest(baseURL: api.connection.baseURL, path: path, query: query, token: api.token)
        }

        static func sections(_ api: PlexServerAPI) -> PlexRequest {
            request(api, "/library/sections")
        }

        /// `includeGuids=1` adds `Guid[]` (imdb/tmdb/tvdb) to every item (verified), which
        /// cross-server matching needs.
        static func items(_ api: PlexServerAPI, library: Library, type: ItemType, updatedSince: Date?, start: Int, size: Int) -> PlexRequest {
            var query: [URLQueryItem] = []
            if let number = type.plexTypeNumber { query.append(URLQueryItem(name: "type", value: String(number))) }
            query.append(URLQueryItem(name: "includeGuids", value: "1"))
            if let updatedSince {
                // Encodes as `updatedAt%3E=<seconds>`, i.e. updatedAt >= seconds. Plex silently ignores
                // unknown filter names, so a typo here would quietly turn every sync into a full sync.
                query.append(URLQueryItem(name: "updatedAt>", value: String(Int(updatedSince.timeIntervalSince1970))))
            }
            // Both are needed: without Start, Plex may omit totalSize.
            query.append(URLQueryItem(name: "X-Plex-Container-Start", value: String(start)))
            query.append(URLQueryItem(name: "X-Plex-Container-Size", value: String(size)))
            return request(api, "/library/sections/\(library.id)/all", query)
        }

        static func metadata(_ api: PlexServerAPI, ratingKey: String) -> PlexRequest {
            request(api, "/library/metadata/\(ratingKey)", [
                URLQueryItem(name: "includeMarkers", value: "1"),
                URLQueryItem(name: "includeChapters", value: "1"),
            ])
        }

        static func children(_ api: PlexServerAPI, ratingKey: String) -> PlexRequest {
            request(api, "/library/metadata/\(ratingKey)/children", [URLQueryItem(name: "includeGuids", value: "1")])
        }

        static func directPlayProbe(_ api: PlexServerAPI, part: MediaPart) -> PlexRequest {
            var request = request(api, part.key)
            request.headers["Range"] = "bytes=0-0"
            return request
        }

        static func timeline(_ api: PlexServerAPI, progress: PlaybackProgress) -> PlexRequest {
            request(api, "/:/timeline", [
                URLQueryItem(name: "ratingKey", value: progress.item.key),
                URLQueryItem(name: "key", value: "/library/metadata/\(progress.item.key)"),
                URLQueryItem(name: "state", value: progress.state.rawValue),
                URLQueryItem(name: "time", value: String(Int((progress.position * 1000).rounded()))),
                URLQueryItem(name: "duration", value: String(Int((progress.duration * 1000).rounded()))),
            ])
        }

        static func scrobble(_ api: PlexServerAPI, ratingKey: String, watched: Bool) -> PlexRequest {
            request(api, watched ? "/:/scrobble" : "/:/unscrobble", [
                URLQueryItem(name: "key", value: ratingKey),
                URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
            ])
        }
    }
}
