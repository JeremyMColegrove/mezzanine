import Foundation
import MediaCore
import Testing
@testable import PlexKit

@Suite struct FixtureDecodingTests {
    @Test func pinCreated() throws {
        let pin = try PlexAccountAPI.decoder.decode(PlexPin.self, from: PlexFixtures.data("plextv/pin-created.json"))
        #expect(pin.id == 666053728)
        #expect(pin.code == "V8XB")
        #expect(pin.authToken == nil)
        #expect(pin.expiresAt == ISO8601DateFormatter().date(from: "2026-11-27T04:17:56Z"))
    }

    @Test func pinPending() throws {
        let pin = try PlexAccountAPI.decoder.decode(PlexPin.self, from: PlexFixtures.data("plextv/pin-pending.json"))
        #expect(pin.authToken == nil)
    }

    /// Documents why we don't use strong=true: its code is too long to type at plex.tv/link.
    @Test func strongPinCodeIsNotALinkCode() throws {
        let pin = try PlexAccountAPI.decoder.decode(PlexPin.self, from: PlexFixtures.data("plextv/pin-created-strong.json"))
        #expect(pin.code.count == 25)
    }
}

@Suite struct RecordedAccountFixtureTests {
    /// Confirms PlexUser's field names against a real (scrubbed) /api/v2/user response.
    @Test func userDecodesFromRecordedResponse() throws {
        let user = try PlexAccountAPI.decoder.decode(PlexUser.self, from: PlexFixtures.data("plextv/user.json"))
        #expect(user.id == 1)
        #expect(user.uuid == "REDACTED-uuid-1")
        #expect(user.username == "REDACTED-username-1")
        #expect(user.title == "REDACTED-friendlyName-1")
        #expect(user.thumb != nil)
    }
}
