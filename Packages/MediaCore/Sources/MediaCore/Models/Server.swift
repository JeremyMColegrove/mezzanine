import Foundation

/// A media server the account can use, with every address it might be reached at.
public struct MediaServer: Sendable, Equatable, Identifiable, Codable {
    /// The server's own stable identifier. Use it to key anything cached per server.
    public let id: String
    public let backend: BackendKind
    public let name: String
    /// False for servers shared with the user by someone else.
    public let owned: Bool
    /// The credential for this server when it differs from the account's (shared Plex servers).
    public let accessToken: String?
    public let connections: [Connection]

    public struct Connection: Sendable, Equatable, Codable {
        public let uri: URL
        /// Advertised as being on the server's own network.
        public let local: Bool
        /// Goes through the backend's relay service (slow; last resort).
        public let relay: Bool

        public init(uri: URL, local: Bool, relay: Bool) {
            self.uri = uri
            self.local = local
            self.relay = relay
        }

        /// Plain HTTP: the credential would cross the network unencrypted.
        public var isInsecure: Bool { uri.scheme?.lowercased() != "https" }
    }

    public init(id: String, backend: BackendKind, name: String, owned: Bool, accessToken: String?, connections: [Connection]) {
        self.id = id
        self.backend = backend
        self.name = name
        self.owned = owned
        self.accessToken = accessToken
        self.connections = connections
    }
}

/// A working route to a server, chosen by probing its connections.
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
