import Foundation
import MediaCore
import Testing
@testable import PlexKit

/// Plex-specific values become MediaCore's backend-neutral ones.
@Suite struct PlexMappingTests {
    @Test(arguments: [
        ("imdb://tt1877830", ExternalID(provider: .imdb, value: "tt1877830")),
        ("tmdb://414906", ExternalID(provider: .tmdb, value: "414906")),
        ("tvdb://15778", ExternalID(provider: .tvdb, value: "15778")),
        ("plex://movie/5d776c6fad5437001f7be040", ExternalID(provider: .plex, value: "movie/5d776c6fad5437001f7be040")),
        ("com.plexapp.agents.imdb://tt0147746?lang=en", ExternalID(provider: .imdb, value: "tt0147746")),
        ("com.plexapp.agents.themoviedb://513?lang=en", ExternalID(provider: .tmdb, value: "513")),
    ])
    func guidsBecomeExternalIDs(guid: String, expected: ExternalID) {
        #expect(ExternalID(plexGuid: guid) == expected)
    }

    @Test func serverLocalGuidsAreDropped() {
        #expect(ExternalID(plexGuid: "local://4100") == nil)
        #expect(ExternalID(plexGuid: "not a guid") == nil)
        #expect(ExternalID(plexGuid: "imdb://") == nil)
    }

    /// Listings carry `Guid[]` with includeGuids=1 (verified on the owner's server).
    @Test func listingWithGuidsHasCatalogueIDs() throws {
        let json = #"{"MediaContainer":{"Metadata":[{"ratingKey":"3688","type":"movie","guid":"plex://movie/5d77","Guid":[{"id":"imdb://tt1877830"},{"id":"tmdb://414906"}],"thumb":"/library/metadata/3688/thumb/1","viewOffset":61500,"parentRatingKey":"9"}]}}"#
        let response = try JSONDecoder().decode(ContainerResponse<MetadataContainer>.self, from: Data(json.utf8))
        let item = try #require(response.MediaContainer.Metadata?.first?.value).item(serverID: "s")
        #expect(item.externalIDs.map(\.description) == ["plex://movie/5d77", "imdb://tt1877830", "tmdb://414906"])
        #expect(item.primaryImage == ImageRef(rawValue: "/library/metadata/3688/thumb/1"))
        #expect(item.resumePosition == 61.5)
        #expect(item.parentID == ItemID(serverID: "s", key: "9"))
    }

    @Test func plexTypeNumbers() {
        #expect([ItemType.movie, .show, .season, .episode, .artist, .album, .track].map(\.plexTypeNumber) == [1, 2, 3, 4, 8, 9, 10])
        #expect(ItemType.other("photo").plexTypeNumber == nil)
    }
}
