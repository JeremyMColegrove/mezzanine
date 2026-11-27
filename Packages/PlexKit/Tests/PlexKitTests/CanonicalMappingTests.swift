import Foundation
import MediaCore
import MediaCoreTestSupport
import Testing
@testable import PlexKit

/// Each recorded Plex response must map to the backend-neutral model in Fixtures/canonical.
/// A future backend records the same titles from its own server and maps them to the same
/// files (apart from IDs), so "does it map the same way?" is a diff.
///
/// After an intended mapping change: `RECORD_CANONICAL=1 swift test --filter CanonicalMappingTests`,
/// then review the diff of Fixtures/canonical.
@Suite struct CanonicalMappingTests {
    static let serverID = "machine-1"

    func check<T: Codable & Equatable>(_ mapped: T, _ name: String) throws {
        if CanonicalFixtures.recording { try CanonicalFixtures.save(mapped, as: name) }
        let expected = try CanonicalFixtures.load(T.self, name)
        #expect(mapped == expected, "Plex mapping differs from Fixtures/canonical/\(name).json")
    }

    static func metadata(_ file: String) throws -> [MetadataDTO] {
        let response = try JSONDecoder().decode(ContainerResponse<MetadataContainer>.self, from: PlexFixtures.data("server/\(file).json"))
        return (response.MediaContainer.Metadata ?? []).compactValues()
    }

    @Test func libraries() throws {
        let response = try JSONDecoder().decode(ContainerResponse<DirectoryContainer>.self, from: PlexFixtures.data("server/sections.json"))
        try check((response.MediaContainer.Directory ?? []).compactValues().map { $0.library(serverID: Self.serverID) }, "libraries")
    }

    @Test(arguments: [("movies-page", "movies-page"), ("shows-page", "shows-page"),
                      ("show-children", "seasons"), ("season-children", "episodes")])
    func listings(file: String, canonical: String) throws {
        try check(try Self.metadata(file).map { $0.item(serverID: Self.serverID) }, canonical)
    }

    @Test(arguments: ["movie-detail", "episode-detail", "detail-dv-p5-mkv", "detail-dv-p7-truehd-atmos",
                      "detail-dv-p8-hdr10plus-mp4", "detail-episode-intro", "detail-hdr10"])
    func details(file: String) throws {
        let dto = try #require(try Self.metadata(file).first)
        try check(dto.detail(serverID: Self.serverID), file.hasPrefix("detail-") ? file : "detail-\(file.replacingOccurrences(of: "-detail", with: ""))")
    }

    @Test func servers() throws {
        let resources = try PlexAccountAPI.decoder.decode([Failable<ResourceDTO>].self, from: PlexFixtures.data("plextv/resources.json"))
        try check(resources.compactValues().compactMap(\.server), "servers")
    }
}
