import Foundation
import os

/// Sends `PlexRequest`s and maps every failure to `PlexError`.
struct PlexHTTPClient: Sendable {
    let session: URLSession
    let client: PlexClientInfo

    private static let logger = Logger(subsystem: PlexKit.subsystem, category: "PlexKit.HTTP")

    func data(for request: PlexRequest) async throws -> Data {
        let urlRequest = request.urlRequest(client: client)
        // Log the path only: query strings and headers can carry tokens.
        Self.logger.debug("\(request.method.rawValue, privacy: .public) \(request.path, privacy: .public)")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw PlexError.from(error)
        }
        guard let http = response as? HTTPURLResponse else { throw PlexError.serverUnreachable }
        if let error = PlexError.from(status: http.statusCode) {
            Self.logger.info("\(request.path, privacy: .public) failed: HTTP \(http.statusCode)")
            throw error
        }
        return data
    }

    func decode<T: Decodable>(_ type: T.Type, from request: PlexRequest, using decoder: JSONDecoder) async throws -> T {
        let data = try await data(for: request)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw PlexError.from(error)
        }
    }
}
