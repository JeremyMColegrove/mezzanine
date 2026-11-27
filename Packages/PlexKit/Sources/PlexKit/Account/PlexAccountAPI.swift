import Foundation

/// Account-level Plex endpoints on plex.tv: sign-in PINs, the user, and the server list.
/// Per-server endpoints (libraries, items, playback) live elsewhere.
public struct PlexAccountAPI: Sendable {
    public static let defaultBaseURL = URL(validLiteral: "https://plex.tv")

    /// Where the user enters a link code, and how to write it in instructions.
    public static let linkURL = URL(validLiteral: "https://plex.tv/link")
    public static let linkDisplayText = "plex.tv/link"

    let http: PlexHTTPClient
    let baseURL: URL

    public init(client: PlexClientInfo, session: URLSession = .shared, baseURL: URL = Self.defaultBaseURL) {
        self.http = PlexHTTPClient(session: session, client: client)
        self.baseURL = baseURL
    }

    /// Creates a short link code (e.g. "V8XB") for plex.tv/link. Expires after about 15 minutes.
    ///
    /// Uses `strong=false`: `strong=true` returns a 25-character code that plex.tv/link does not accept.
    public func createPin() async throws -> PlexPin {
        try await http.decode(PlexPin.self, from: Endpoint.createPin(baseURL), using: Self.decoder)
    }

    /// Re-reads a PIN. `authToken` is set once the user has linked it. Throws `.notFound` once expired.
    public func pin(id: Int) async throws -> PlexPin {
        try await http.decode(PlexPin.self, from: Endpoint.pin(baseURL, id: id), using: Self.decoder)
    }

    /// The account the token belongs to. Throws `.unauthorized` if the token is invalid.
    public func user(token: String) async throws -> PlexUser {
        try await http.decode(PlexUser.self, from: Endpoint.user(baseURL, token: token), using: Self.decoder)
    }

    /// Every server the account can use, owned and shared, with their connections and tokens.
    public func servers(token: String) async throws -> [MediaServer] {
        let resources = try await http.decode([Failable<ResourceDTO>].self, from: Endpoint.resources(baseURL, token: token),
                                              using: Self.decoder)
        return resources.compactValues().compactMap(\.server)
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Request builders, separate so tests can check them without a network.
    enum Endpoint {
        static func createPin(_ base: URL) -> PlexRequest {
            PlexRequest(method: .post, baseURL: base, path: "api/v2/pins", query: [URLQueryItem(name: "strong", value: "false")])
        }

        static func pin(_ base: URL, id: Int) -> PlexRequest {
            PlexRequest(baseURL: base, path: "api/v2/pins/\(id)")
        }

        static func user(_ base: URL, token: String) -> PlexRequest {
            PlexRequest(baseURL: base, path: "api/v2/user", token: token)
        }

        static func resources(_ base: URL, token: String) -> PlexRequest {
            PlexRequest(baseURL: base, path: "api/v2/resources", query: [
                URLQueryItem(name: "includeHttps", value: "1"),
                URLQueryItem(name: "includeRelay", value: "1"),
            ], token: token)
        }
    }
}
