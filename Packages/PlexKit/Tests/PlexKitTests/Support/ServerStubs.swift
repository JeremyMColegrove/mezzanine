import Foundation
import MediaCore
@testable import PlexKit

extension MediaServer {
    static func stub(id: String = "machine-1", token: String? = "server-token", connections: [MediaServer.Connection] = []) -> MediaServer {
        MediaServer(id: id, backend: .plex, name: "Test Server", owned: true, accessToken: token, connections: connections)
    }
}

extension PlexServerAPI {
    /// A client pointed at a fixed base URL (no network unless the session is stubbed).
    static func stub(baseURL: URL = URL(string: "https://pms.test:32400")!, session: URLSession = .shared, pageSize: Int = 200) -> PlexServerAPI {
        let connection = ServerConnection(server: .stub(), baseURL: baseURL, kind: .local, latency: .milliseconds(5))
        return PlexServerAPI(connection: connection, token: "server-token", client: PlexFixtures.client, session: session, pageSize: pageSize)
    }
}

extension Library {
    static let movies = Library(id: "2", serverID: "machine-1", title: "Movies", type: .movie, updatedAt: nil)
}

func queryValue(_ url: URL?, _ name: String) -> String? {
    url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == name }?.value
}
