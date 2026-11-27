import Foundation

/// One entry of `/api/v2/resources` (verified: see docs/plex-api-notes.md).
struct ResourceDTO: Decodable {
    let name: String?
    let provides: String?        // comma-separated, e.g. "server" or "client,player"
    let owned: Bool?
    let accessToken: String?
    let clientIdentifier: String?
    let productVersion: String?
    let presence: Bool?
    let connections: [Failable<ConnectionDTO>]?

    struct ConnectionDTO: Decodable {
        let uri: String
        let local: Bool?
        let relay: Bool?
        let IPv6: Bool?
    }

    var isServer: Bool {
        (provides ?? "").split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "server" }
    }

    var server: MediaServer? {
        guard isServer, let clientIdentifier else { return nil }
        let connections = (connections ?? []).compactValues().compactMap { connection -> MediaServer.Connection? in
            guard let uri = URL(string: connection.uri) else { return nil }
            return MediaServer.Connection(uri: uri, local: connection.local ?? false,
                                          relay: connection.relay ?? false, ipv6: connection.IPv6 ?? false)
        }
        return MediaServer(id: clientIdentifier, name: name ?? "Plex Media Server", owned: owned ?? false,
                           accessToken: accessToken, productVersion: productVersion,
                           presence: presence ?? false, connections: connections)
    }
}
