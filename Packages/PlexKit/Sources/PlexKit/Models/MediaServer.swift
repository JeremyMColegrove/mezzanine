import Foundation

/// A Plex Media Server the account can use (owned or shared), from `/api/v2/resources`.
public struct MediaServer: Sendable, Equatable, Identifiable, Codable {
    /// The server's machine identifier. Stable; use it to key anything cached per server.
    public let id: String
    public let name: String
    public let owned: Bool
    /// Token for this server. For shared servers it differs from the account token.
    public let accessToken: String?
    public let productVersion: String?
    /// Whether plex.tv last saw the server online.
    public let presence: Bool
    public let connections: [Connection]

    public struct Connection: Sendable, Equatable, Codable {
        public let uri: URL
        public let local: Bool
        public let relay: Bool
        public let ipv6: Bool

        public init(uri: URL, local: Bool, relay: Bool, ipv6: Bool = false) {
            self.uri = uri
            self.local = local
            self.relay = relay
            self.ipv6 = ipv6
        }
    }

    public init(id: String, name: String, owned: Bool, accessToken: String?, productVersion: String? = nil,
                presence: Bool = true, connections: [Connection]) {
        self.id = id
        self.name = name
        self.owned = owned
        self.accessToken = accessToken
        self.productVersion = productVersion
        self.presence = presence
        self.connections = connections
    }
}

/// A working route to a server, chosen by `ServerConnector`.
public struct ServerConnection: Sendable, Equatable {
    public enum Kind: Int, Sendable, Comparable {
        case local, remote, relay
        public static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let server: MediaServer
    public let baseURL: URL
    public let kind: Kind
    public let latency: Duration

    public init(server: MediaServer, baseURL: URL, kind: Kind, latency: Duration) {
        self.server = server
        self.baseURL = baseURL
        self.kind = kind
        self.latency = latency
    }
}
