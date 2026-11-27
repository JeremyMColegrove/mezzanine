import Foundation

/// Talks to one Plex Media Server over a chosen connection.
public struct PlexServerAPI: MediaServerBackend {
    public let connection: ServerConnection
    let http: PlexHTTPClient
    let token: String
    let pageSize: Int

    public var serverID: String { connection.server.id }

    /// - Parameter token: the server's own `accessToken` when it has one (always for shared
    ///   servers); otherwise the account token.
    public init(connection: ServerConnection, token: String, client: PlexClientInfo,
                session: URLSession = .shared, pageSize: Int = 200) {
        self.connection = connection
        self.http = PlexHTTPClient(session: session, client: client)
        self.token = token
        self.pageSize = pageSize
    }

    /// Uses the server's own token, falling back to the account token.
    public init(connection: ServerConnection, accountToken: String, client: PlexClientInfo, session: URLSession = .shared) {
        self.init(connection: connection, token: connection.server.accessToken ?? accountToken, client: client, session: session)
    }

    // MARK: Library

    public func libraries() async throws -> [Library] {
        let response = try await http.decode(ContainerResponse<DirectoryContainer>.self,
                                             from: Endpoint.sections(self), using: JSONDecoder())
        return (response.MediaContainer.Directory ?? []).compactValues().map { $0.library(serverID: serverID) }
    }

    public func items(in library: Library, type: ItemType? = nil, updatedSince: Date? = nil) -> AsyncThrowingStream<[MediaItem], Error> {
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

    public func item(_ id: ItemID) async throws -> MediaItemDetail {
        let response = try await http.decode(ContainerResponse<MetadataContainer>.self,
                                             from: Endpoint.metadata(self, ratingKey: id.ratingKey), using: JSONDecoder())
        guard let dto = (response.MediaContainer.Metadata ?? []).compactValues().first else { throw PlexError.notFound }
        return dto.detail(serverID: serverID)
    }

    public func children(of id: ItemID) async throws -> [MediaItem] {
        let response = try await http.decode(ContainerResponse<MetadataContainer>.self,
                                             from: Endpoint.children(self, ratingKey: id.ratingKey), using: JSONDecoder())
        return (response.MediaContainer.Metadata ?? []).compactValues().map { $0.item(serverID: serverID) }
    }

    // MARK: URLs for players and image loaders (token in the query; never log these)

    public func imageURL(for path: String, width: Int, height: Int) -> URL? {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return URL(string: path) }
        return url(path: "/photo/:/transcode", query: [
            URLQueryItem(name: "width", value: String(width)),
            URLQueryItem(name: "height", value: String(height)),
            URLQueryItem(name: "minSize", value: "1"),
            URLQueryItem(name: "upscale", value: "1"),
            URLQueryItem(name: "url", value: path),
        ])
    }

    public func directPlayURL(for part: MediaPart) -> URL? {
        url(path: part.key, query: [])
    }

    public func subtitleURL(for stream: MediaStream) -> URL? {
        stream.key.flatMap { url(path: $0, query: []) }
    }

    func url(path: String, query: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(url: connection.baseURL, resolvingAgainstBaseURL: false) else { return nil }
        components.path = path.hasPrefix("/") ? path : "/" + path
        components.queryItems = query + [URLQueryItem(name: "X-Plex-Token", value: token)]
        return components.url
    }

    // MARK: Progress

    public func reportTimeline(_ event: TimelineEvent) async throws {
        _ = try await http.data(for: Endpoint.timeline(self, event: event))
    }

    public func markWatched(_ id: ItemID, watched: Bool) async throws {
        _ = try await http.data(for: Endpoint.scrobble(self, ratingKey: id.ratingKey, watched: watched))
    }

    // MARK: Requests

    enum Endpoint {
        static func request(_ api: PlexServerAPI, _ path: String, _ query: [URLQueryItem] = []) -> PlexRequest {
            PlexRequest(baseURL: api.connection.baseURL, path: path, query: query, token: api.token)
        }

        static func sections(_ api: PlexServerAPI) -> PlexRequest {
            request(api, "/library/sections")
        }

        static func items(_ api: PlexServerAPI, library: Library, type: ItemType, updatedSince: Date?, start: Int, size: Int) -> PlexRequest {
            var query: [URLQueryItem] = []
            if let number = type.plexTypeNumber { query.append(URLQueryItem(name: "type", value: String(number))) }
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
            request(api, "/library/metadata/\(ratingKey)/children")
        }

        static func timeline(_ api: PlexServerAPI, event: TimelineEvent) -> PlexRequest {
            request(api, "/:/timeline", [
                URLQueryItem(name: "ratingKey", value: event.item.ratingKey),
                URLQueryItem(name: "key", value: "/library/metadata/\(event.item.ratingKey)"),
                URLQueryItem(name: "state", value: event.state.rawValue),
                URLQueryItem(name: "time", value: String(Int((event.time * 1000).rounded()))),
                URLQueryItem(name: "duration", value: String(Int((event.duration * 1000).rounded()))),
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
