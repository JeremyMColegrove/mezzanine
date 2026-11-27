import Foundation
import Testing

@Suite struct FixtureScrubberTests {
    func scrub(_ json: String) throws -> String {
        String(decoding: try FixtureScrubber().scrub(Data(json.utf8)), as: UTF8.self)
    }

    @Test func removesTokens() throws {
        let out = try scrub(#"{"authToken":"abcdef123456","nested":[{"accessToken":"zzz999zzz"}],"pending":null}"#)
        #expect(!out.contains("abcdef123456"))
        #expect(!out.contains("zzz999zzz"))
        #expect(out.contains("REDACTED-TOKEN"))
        #expect(out.contains(#""pending" : null"#))
    }

    @Test func replacesIdentifiersConsistently() throws {
        let json = #"[{"clientIdentifier":"0123456789abcdef","connections":[{"uri":"http://host/0123456789abcdef"}]},{"clientIdentifier":"0123456789abcdef"}]"#
        let out = try scrub(json)
        #expect(!out.contains("0123456789abcdef"))
        #expect(out.components(separatedBy: "REDACTED-clientIdentifier-1").count == 4)
    }

    @Test func replacesAddressesIncludingPlexDirectHostnames() throws {
        let uri = "https://192-168-1-10.0123456789abcdef0123456789abcdef.plex.direct:32400"
        let out = try scrub(#"{"connections":[{"address":"192.168.1.10","uri":"\#(uri)"},{"address":"fd00:1:2:3::5"}]}"#)
        #expect(!out.contains("192.168.1.10"))
        #expect(!out.contains("192-168-1-10"))
        #expect(!out.contains("0123456789abcdef0123456789abcdef"))
        #expect(out.contains("192.0.2.1"))
        #expect(out.contains("https://192-0-2-1.redacted.plex.direct:32400"), "same address maps to the same fake")
    }

    @Test func dropsGeolocationAndPersonalFields() throws {
        let out = try scrub(#"{"email":"me@example.com","username":"me","location":{"city":"Somewhere"},"id":12345}"#)
        #expect(!out.contains("me@example.com"))
        #expect(!out.contains("Somewhere"))
        #expect(!out.contains("12345"))
    }
}

@Suite struct FixtureScrubberLeakTests {
    func scrub(_ json: String) throws -> String {
        String(decoding: try FixtureScrubber().scrub(Data(json.utf8)), as: UTF8.self)
    }

    @Test func replacesCustomDomainsEverywhere() throws {
        let out = try scrub(#"{"connections":[{"address":"media.example-family.org","uri":"https://media.example-family.org:443"}]}"#)
        #expect(!out.contains("example-family"))
        #expect(out.contains(#""address" : "host-1.example.com""#))
        #expect(out.contains("https://host-1.example.com:443"))
    }

    @Test func removesSecretsServicesAndBillingIDs() throws {
        let out = try scrub(#"{"secret":"s3cr3tvalue","services":[{"endpoint":"https://x.example.net","token":"t"}],"subscription":{"paymentNotificationId":987654,"active":true}}"#)
        #expect(!out.contains("s3cr3tvalue"))
        #expect(!out.contains("x.example.net"))
        #expect(!out.contains("987654"))
        #expect(out.contains(#""active" : true"#))
    }
}
