import Foundation
import Testing
@testable import PlexKit

@Suite struct ServerConnectorTests {
    static func candidate(_ kind: ServerConnection.Kind, ms: Int, host: String = "h") -> ServerConnection {
        ServerConnection(server: .stub(), baseURL: URL(string: "https://\(host)-\(kind)-\(ms).test")!, kind: kind, latency: .milliseconds(ms))
    }

    @Test func prefersLocalThenFastestRemoteThenRelay() {
        let slowLocal = Self.candidate(.local, ms: 300)
        let fastRemote = Self.candidate(.remote, ms: 10)
        let slowRemote = Self.candidate(.remote, ms: 90)
        let relay = Self.candidate(.relay, ms: 1)
        #expect(ServerConnector.best(of: [fastRemote, relay, slowLocal, slowRemote]) == slowLocal)
        #expect(ServerConnector.best(of: [slowRemote, relay, fastRemote]) == fastRemote)
        #expect(ServerConnector.best(of: [relay]) == relay)
        #expect(ServerConnector.best(of: []) == nil)
    }

    static func identity(_ machineID: String) -> StubURLProtocol.Reply {
        .json(status: 200, body: Data(#"{"MediaContainer":{"machineIdentifier":"\#(machineID)","version":"1.43.6"}}"#.utf8))
    }

    @Test func connectsOnlyToTheRightServer() async throws {
        let wrongServer = StubServer { _ in Self.identity("someone-else") }   // e.g. a reused LAN address
        let unreachable = StubServer { _ in .failure(.timedOut) }
        let remote = StubServer { _ in Self.identity("machine-1") }
        let server = MediaServer.stub(connections: [
            .init(uri: wrongServer.baseURL, local: true, relay: false),
            .init(uri: unreachable.baseURL, local: true, relay: false),
            .init(uri: remote.baseURL, local: false, relay: false),
        ])
        let connection = try await ServerConnector(client: PlexFixtures.client, session: remote.session).connect(to: server)
        #expect(connection.baseURL == remote.baseURL)
        #expect(connection.kind == .remote)
    }

    @Test func workingLocalWins() async throws {
        let local = StubServer { _ in Self.identity("machine-1") }
        let remote = StubServer { _ in Self.identity("machine-1") }
        let relay = StubServer { _ in Self.identity("machine-1") }
        let server = MediaServer.stub(connections: [
            .init(uri: relay.baseURL, local: false, relay: true),
            .init(uri: remote.baseURL, local: false, relay: false),
            .init(uri: local.baseURL, local: true, relay: false),
        ])
        let connection = try await ServerConnector(client: PlexFixtures.client, session: local.session).connect(to: server)
        #expect(connection.kind == .local)
        #expect(connection.baseURL == local.baseURL)
    }

    @Test func relayIsUsedWhenNothingElseWorks() async throws {
        let down = StubServer { _ in .failure(.cannotConnectToHost) }
        let relay = StubServer { _ in Self.identity("machine-1") }
        let server = MediaServer.stub(connections: [
            .init(uri: down.baseURL, local: true, relay: false),
            .init(uri: relay.baseURL, local: false, relay: true),
        ])
        let connection = try await ServerConnector(client: PlexFixtures.client, session: relay.session).connect(to: server)
        #expect(connection.kind == .relay)
    }

    @Test func noWorkingConnectionIsUnreachable() async {
        let down = StubServer { _ in .failure(.cannotConnectToHost) }
        let server = MediaServer.stub(connections: [.init(uri: down.baseURL, local: true, relay: false)])
        await #expect(throws: PlexError.serverUnreachable) {
            try await ServerConnector(client: PlexFixtures.client, session: down.session).connect(to: server)
        }
    }
}
