import Foundation
import Testing
@testable import PlexKit

@Suite struct ErrorMappingTests {
    @Test(arguments: [(401, PlexError.unauthorized), (404, .notFound), (500, .http(status: 500)), (403, .http(status: 403))])
    func statusCodes(status: Int, expected: PlexError) {
        #expect(PlexError.from(status: status) == expected)
    }

    @Test func successIsNotAnError() {
        #expect(PlexError.from(status: 200) == nil)
        #expect(PlexError.from(status: 201) == nil)
    }

    @Test func expiredPinIsNotFound() async {
        let server = StubServer { _ in PlexFixtures.reply("plextv/pin-not-found.json", status: 404) }
        let api = PlexAccountAPI(client: PlexFixtures.client, session: server.session, baseURL: server.baseURL)
        await #expect(throws: PlexError.notFound) { try await api.pin(id: 1) }
    }

    @Test func badTokenIsUnauthorized() async {
        let server = StubServer { _ in PlexFixtures.reply("plextv/user-unauthorized.json", status: 401) }
        let api = PlexAccountAPI(client: PlexFixtures.client, session: server.session, baseURL: server.baseURL)
        await #expect(throws: PlexError.unauthorized) { try await api.user(token: "invalid") }
    }

    @Test(arguments: [URLError.Code.cannotConnectToHost, .timedOut, .notConnectedToInternet, .cannotFindHost, .secureConnectionFailed])
    func networkFailuresAreUnreachable(code: URLError.Code) async {
        let server = StubServer { _ in .failure(code) }
        let api = PlexAccountAPI(client: PlexFixtures.client, session: server.session, baseURL: server.baseURL)
        await #expect(throws: PlexError.serverUnreachable) { try await api.createPin() }
    }

    @Test func malformedBodyIsDecodingError() async {
        let server = StubServer { _ in .json(status: 200, body: Data(#"{"id":"not a number"}"#.utf8)) }
        let api = PlexAccountAPI(client: PlexFixtures.client, session: server.session, baseURL: server.baseURL)
        await #expect {
            try await api.createPin()
        } throws: { error in
            if case .decoding = error as? PlexError { return true }
            return false
        }
    }
}
