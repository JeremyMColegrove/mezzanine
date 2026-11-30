import Foundation
import MediaCore
import Testing
@testable import PlexKit

@Suite struct RequestBuildingTests {
    let base = URL(string: "https://plex.tv")!

    @Test func everyRequestSendsClientHeaders() {
        let request = PlexAccountAPI.Endpoint.pin(base, id: 1).urlRequest(client: PlexFixtures.client)
        let headers = request.allHTTPHeaderFields ?? [:]
        #expect(headers["Accept"] == "application/json")
        #expect(headers["X-Plex-Product"] == "Mezzanine")
        #expect(headers["X-Plex-Version"] == "1.2.3")
        #expect(headers["X-Plex-Client-Identifier"] == "test-client-id")
        #expect(headers["X-Plex-Platform"] == "macOS")
        #expect(headers["X-Plex-Platform-Version"] == "15.0")
        #expect(headers["X-Plex-Device"] == "Mac")
        #expect(headers["X-Plex-Device-Name"] == "Test Mac")
        #expect(headers["X-Plex-Token"] == nil)
    }

    @Test func tokenIsSentAsHeaderNotInURL() {
        let request = PlexAccountAPI.Endpoint.user(base, token: "secret").urlRequest(client: PlexFixtures.client)
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == "secret")
        #expect(request.url?.absoluteString.contains("secret") == false)
    }

    @Test func linkCodeOpensPlexLinkWithTheCodeFilledIn() {
        #expect(PlexAccountAPI.prefilledLinkURL(code: "9S9N")?.absoluteString == "https://www.plex.tv/link/?pin=9S9N")
    }

    @Test func createPinRequestsShortLinkCode() {
        let request = PlexAccountAPI.Endpoint.createPin(base).urlRequest(client: PlexFixtures.client)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://plex.tv/api/v2/pins?strong=false")
    }

    @Test func pinRequest() {
        let request = PlexAccountAPI.Endpoint.pin(base, id: 666053728).urlRequest(client: PlexFixtures.client)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://plex.tv/api/v2/pins/666053728")
    }

    @Test func userRequest() {
        let request = PlexAccountAPI.Endpoint.user(base, token: "t").urlRequest(client: PlexFixtures.client)
        #expect(request.url?.absoluteString == "https://plex.tv/api/v2/user")
    }

    @Test func resourcesRequest() {
        let request = PlexAccountAPI.Endpoint.resources(base, token: "t").urlRequest(client: PlexFixtures.client)
        #expect(request.url?.absoluteString == "https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")
    }

    @Test func linkConstants() {
        #expect(PlexAccountAPI.linkURL.absoluteString == "https://plex.tv/link")
        #expect(PlexAccountAPI.linkDisplayText == "plex.tv/link")
    }
}
