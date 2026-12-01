import Foundation
import MediaCore

/// One Plex HTTP request, before the client headers are attached.
struct PlexRequest: Sendable, Equatable {
    enum Method: String, Sendable { case get = "GET", post = "POST", put = "PUT", delete = "DELETE" }

    var method: Method = .get
    var baseURL: URL
    var path: String
    var query: [URLQueryItem] = []
    var token: String?
    var timeout: TimeInterval = 15
    var headers: [String: String] = [:]
    /// Sent as is (e.g. an image upload); set `Content-Type` in `headers`.
    var body: Data?

    var url: URL { baseURL.plexURL(path: path, query: query) }

    func urlRequest(client: ClientInfo) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method.rawValue
        request.httpBody = body
        for (name, value) in client.plexHeaders(token: token).merging(headers, uniquingKeysWith: { _, extra in extra }) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

extension URL {
    /// `path` appended to this URL's own path (so a server behind a reverse proxy at
    /// `https://host/plex` keeps its `/plex` prefix), with `query` replacing any query.
    func plexURL(path: String, query: [URLQueryItem]) -> URL {
        // A key from the server can carry its own query (online trailers:
        // `/services/iva/assets/1/video.mp4?fmt=4&bitrate=750`). Kept as a query, not encoded into
        // the path, where the server can't find it (404).
        let split = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathOnly = split.first.map(String.init) ?? ""
        let ownQuery = split.count > 1 ? (URLComponents(string: "?" + split[1])?.queryItems ?? []) : []
        let relative = pathOnly.hasPrefix("/") ? String(pathOnly.dropFirst()) : pathOnly
        let joined = relative.isEmpty ? self : appending(path: relative)
        let items = ownQuery + query
        guard !items.isEmpty, var components = URLComponents(url: joined, resolvingAgainstBaseURL: false) else { return joined }
        components.queryItems = items
        // `URLComponents` leaves `+` as is, which servers read as a space: Plex's profile
        // directives are joined by a literal `+`.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        // Only nil for invalid components, which `joined` (a valid URL) can't produce.
        return components.url ?? joined
    }

    /// A URL from a literal that is known to be valid. Traps on a typo, which tests catch.
    init(validLiteral literal: StaticString) {
        guard let url = URL(string: "\(literal)") else { preconditionFailure("Invalid URL literal: \(literal)") }
        self = url
    }
}
