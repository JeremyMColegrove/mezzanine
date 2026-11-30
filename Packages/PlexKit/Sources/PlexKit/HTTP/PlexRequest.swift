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

    var url: URL { baseURL.plexURL(path: path, query: query) }

    func urlRequest(client: ClientInfo) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method.rawValue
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
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let joined = relative.isEmpty ? self : appending(path: relative)
        guard !query.isEmpty, var components = URLComponents(url: joined, resolvingAgainstBaseURL: false) else { return joined }
        components.queryItems = query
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
