import Foundation
import MediaCore

/// The Plex backend's entry point: link-code sign-in through plex.tv, the account's servers
/// (owned and shared), and a connected client per server.
public struct PlexAccountProvider: AccountProvider {
    public var backend: BackendKind { .plex }
    public var displayName: String { "Plex" }

    let api: PlexAccountAPI
    let connector: ServerConnector
    let session: URLSession

    /// - Parameter allowInsecureConnections: also try plain-HTTP server addresses. Off by default:
    ///   over HTTP the server token crosses the network unencrypted, and a device that answers at a
    ///   server's LAN address could impersonate it (see `ServerConnector`).
    public init(client: ClientInfo, allowInsecureConnections: Bool = false, session: URLSession = .shared) {
        self.api = PlexAccountAPI(client: client, session: session)
        self.connector = ServerConnector(client: client, session: session, allowInsecure: allowInsecureConnections)
        self.session = session
    }

    public func signIn() -> AsyncThrowingStream<SignInEvent, Error> {
        PinSignIn(api: api).events()
    }

    public func refresh(_ session: AccountSession) async throws -> Account {
        try await api.user(token: session.token).account
    }

    public func servers(for session: AccountSession) async throws -> [MediaServer] {
        try await api.servers(token: session.token)
    }

    public func homeUsers(for session: AccountSession) async throws -> [HomeUser] {
        try await api.homeUsers(token: session.token)
    }

    public func switchUser(to user: HomeUser, pin: String?, from session: AccountSession) async throws -> AccountSession {
        try await api.switchUser(uuid: user.id, pin: pin, token: session.token)
    }

    public func connect(to server: MediaServer, session: AccountSession) async throws -> any MediaServerBackend {
        let connection = try await connector.connect(to: server)
        return PlexServerAPI(connection: connection, accountToken: session.token, client: api.http.client, session: self.session)
    }
}
