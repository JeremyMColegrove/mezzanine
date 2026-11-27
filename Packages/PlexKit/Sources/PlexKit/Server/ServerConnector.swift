import Foundation
import os

/// Chooses how to reach a server: probe every connection's `/identity` in parallel, then prefer
/// local, then remote by measured latency, with relay last.
///
/// A connection counts only if it answers with the server's own machine identifier, so a reused
/// LAN address can't connect us to the wrong server. Local connections advertised by Plex are not
/// always reachable (e.g. a server in Docker advertising its container address), so nothing is
/// assumed: everything is probed, with a short timeout.
public struct ServerConnector: Sendable {
    let session: URLSession
    let client: PlexClientInfo
    let timeout: TimeInterval

    private static let logger = Logger(subsystem: PlexKit.subsystem, category: "PlexKit.Connect")

    public init(client: PlexClientInfo, session: URLSession = .shared, timeout: TimeInterval = 3) {
        self.client = client
        self.session = session
        self.timeout = timeout
    }

    public func connect(to server: MediaServer) async throws -> ServerConnection {
        let reachable = try await withThrowingTaskGroup(of: ServerConnection?.self) { group in
            for connection in server.connections {
                group.addTask { await probe(connection, of: server) }
            }
            var results: [ServerConnection] = []
            for try await result in group {
                guard let result else { continue }
                if result.kind == .local {
                    // Nothing beats a working local connection; stop waiting for the rest.
                    group.cancelAll()
                    return [result]
                }
                results.append(result)
            }
            return results
        }
        guard let best = Self.best(of: reachable) else {
            Self.logger.info("No reachable connection for a server with \(server.connections.count) connections")
            throw PlexError.serverUnreachable
        }
        Self.logger.debug("Connected via \(String(describing: best.kind), privacy: .public) in \(best.latency, privacy: .public)")
        return best
    }

    /// Local, then remote, then relay; within a kind, the fastest.
    static func best(of candidates: [ServerConnection]) -> ServerConnection? {
        candidates.min { ($0.kind, $0.latency) < ($1.kind, $1.latency) }
    }

    func probe(_ connection: MediaServer.Connection, of server: MediaServer) async -> ServerConnection? {
        let http = PlexHTTPClient(session: session, client: client)
        let request = PlexRequest(baseURL: connection.uri, path: "identity", timeout: timeout)
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let identity = try await http.decode(ContainerResponse<IdentityDTO>.self, from: request, using: JSONDecoder())
            guard identity.MediaContainer.machineIdentifier == server.id else { return nil }
            let kind: ServerConnection.Kind = connection.relay ? .relay : connection.local ? .local : .remote
            return ServerConnection(server: server, baseURL: connection.uri, kind: kind, latency: clock.now - start)
        } catch {
            return nil
        }
    }
}
