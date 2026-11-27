import Foundation

/// One Plex HTTP request, before the client headers are attached.
struct PlexRequest: Sendable, Equatable {
    enum Method: String, Sendable { case get = "GET", post = "POST", put = "PUT", delete = "DELETE" }

    var method: Method = .get
    var baseURL: URL
    var path: String
    var query: [URLQueryItem] = []
    var token: String?
    var timeout: TimeInterval = 15

    var url: URL {
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var components = URLComponents(url: baseURL.appending(path: relative), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        return components?.url ?? baseURL.appending(path: relative)
    }

    func urlRequest(client: PlexClientInfo) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method.rawValue
        for (name, value) in client.headers(token: token) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

extension URL {
    /// A URL from a literal that is known to be valid. Traps on a typo, which tests catch.
    init(validLiteral literal: StaticString) {
        guard let url = URL(string: "\(literal)") else { preconditionFailure("Invalid URL literal: \(literal)") }
        self = url
    }
}
