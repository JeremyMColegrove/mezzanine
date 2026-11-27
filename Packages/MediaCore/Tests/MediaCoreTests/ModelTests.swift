import Foundation
import MediaCore
import MediaCoreTestSupport
import Testing

@Suite struct DynamicRangeTests {
    let p8 = DolbyVision(profile: 8, level: 6, baseLayerCompatibility: 1, hasEnhancementLayer: false, version: "1.0")

    @Test func dolbyVisionWinsOverItsHDR10Base() {
        #expect(DynamicRange.from(colorTransfer: "smpte2084", dolbyVision: p8, hdr10Plus: true) == .dolbyVision(profile: 8))
    }

    @Test func transferFunctions() {
        #expect(DynamicRange.from(colorTransfer: "smpte2084", dolbyVision: nil, hdr10Plus: false) == .hdr10)
        #expect(DynamicRange.from(colorTransfer: "smpte2084", dolbyVision: nil, hdr10Plus: true) == .hdr10Plus)
        #expect(DynamicRange.from(colorTransfer: "arib-std-b67", dolbyVision: nil, hdr10Plus: false) == .hlg)
        #expect(DynamicRange.from(colorTransfer: "bt709", dolbyVision: nil, hdr10Plus: false) == .sdr)
        #expect(DynamicRange.from(colorTransfer: nil, dolbyVision: nil, hdr10Plus: false) == .sdr)
    }
}

@Suite struct CodingTests {
    func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try CanonicalFixtures.encoder.encode(value), as: UTF8.self)
    }

    /// Open enums are stored as plain strings, so a database column or fixture stays readable.
    @Test func openEnumsAreStrings() throws {
        let encoded = try JSONDecoder().decode([String].self, from: CanonicalFixtures.encoder.encode([ItemType.movie, .other("photo")]))
        #expect(encoded == ["movie", "photo"])
        let decoded = try JSONDecoder().decode([ItemType].self, from: Data(#"["episode","clip"]"#.utf8))
        #expect(decoded == [.episode, .other("clip")])
        let kinds = try JSONDecoder().decode([Marker.Kind].self, from: Data(#"["intro","ad"]"#.utf8))
        #expect(kinds == [.intro, .other("ad")])
    }

    @Test func calendarDates() throws {
        #expect(CalendarDate(iso8601: "2022-03-01") == CalendarDate(year: 2022, month: 3, day: 1))
        #expect(CalendarDate(iso8601: "2022-03-01T00:00:00.0000000Z") == CalendarDate(year: 2022, month: 3, day: 1))
        #expect(CalendarDate(iso8601: "2022-13-01") == nil)
        #expect(CalendarDate(iso8601: "March 2022") == nil)
        #expect(try json(CalendarDate(year: 999, month: 1, day: 2)) == #""0999-01-02""#)
        #expect(CalendarDate(year: 2021, month: 12, day: 31) < CalendarDate(year: 2022, month: 1, day: 1))
    }

    @Test func accountFallsBackToUsername() {
        #expect(Account(backend: .init(rawValue: "x"), id: "1", username: "me", displayName: "").displayName == "me")
        #expect(Account(backend: .init(rawValue: "x"), id: "1", username: "me", displayName: "Me").displayName == "Me")
    }

    @Test func insecureConnections() {
        #expect(MediaServer.Connection(uri: URL(string: "http://10.0.0.2:32400")!, local: true, relay: false).isInsecure)
        #expect(!MediaServer.Connection(uri: URL(string: "https://a.example:443")!, local: false, relay: false).isInsecure)
    }
}

/// Every canonical fixture must decode, so modules above the backends can rely on them.
@Suite struct CanonicalFixtureTests {
    @Test func canonicalFilesDecode() throws {
        #expect(try !CanonicalFixtures.load([Library].self, "libraries").isEmpty)
        #expect(try !CanonicalFixtures.load([MediaItem].self, "movies-page").isEmpty)
        #expect(try !CanonicalFixtures.load([MediaServer].self, "servers").isEmpty)
        let detail = try CanonicalFixtures.load(MediaItemDetail.self, "detail-dv-p7-truehd-atmos")
        let streams = detail.item.media.first?.parts.first?.streams ?? []
        #expect(streams.contains { $0.dynamicRange == .dolbyVision(profile: 7) })
        #expect(streams.contains { $0.isAtmos })
        let movie = try CanonicalFixtures.load(MediaItemDetail.self, "detail-movie")
        #expect(movie.item.externalIDs.contains(ExternalID(provider: .imdb, value: "tt1877830")))
    }
}
