import Foundation
import MediaCore
import Testing
@testable import PlexKit

/// Decodes recorded (scrubbed) responses from a real Plex Media Server 1.43.6.
@Suite struct ServerFixtureDecodingTests {
    func metadata(_ file: String) throws -> [MediaItem] {
        let response = try JSONDecoder().decode(ContainerResponse<MetadataContainer>.self, from: PlexFixtures.data("server/\(file)"))
        return (response.MediaContainer.Metadata ?? []).compactValues().map { $0.item(serverID: "machine-1") }
    }

    func detail(_ file: String) throws -> MediaItemDetail {
        let response = try JSONDecoder().decode(ContainerResponse<MetadataContainer>.self, from: PlexFixtures.data("server/\(file)"))
        let dto = try #require(response.MediaContainer.Metadata?.first?.value)
        return dto.detail(serverID: "machine-1")
    }

    @Test func identity() throws {
        let identity = try JSONDecoder().decode(ContainerResponse<IdentityDTO>.self, from: PlexFixtures.data("server/identity.json"))
        #expect(identity.MediaContainer.machineIdentifier == "REDACTED-machineIdentifier-1")
        #expect(identity.MediaContainer.version == "1.43.6.11212-fa660d0cd")
    }

    @Test func sections() throws {
        let response = try JSONDecoder().decode(ContainerResponse<DirectoryContainer>.self, from: PlexFixtures.data("server/sections.json"))
        let libraries = (response.MediaContainer.Directory ?? []).compactValues().map { $0.library(serverID: "machine-1") }
        #expect(libraries.map(\.id) == ["2", "3", "1", "6"])
        #expect(libraries.map(\.type) == [.movie, .show, .artist, .movie])
        #expect(libraries.allSatisfy { $0.updatedAt != nil })
    }

    @Test func moviesPage() throws {
        let response = try JSONDecoder().decode(ContainerResponse<MetadataContainer>.self, from: PlexFixtures.data("server/movies-page.json"))
        #expect(response.MediaContainer.totalSize == 35)
        #expect(response.MediaContainer.offset == 0)
        let items = try metadata("movies-page.json")
        #expect(items.map(\.id.key) == ["3688", "4057"])
        #expect(items.allSatisfy { $0.type == .movie && !$0.media.isEmpty })
    }

    @Test func movieDetail() throws {
        let detail = try detail("movie-detail.json")
        let item = detail.item
        #expect(item.id == ItemID(serverID: "machine-1", key: "3688"))
        #expect(item.externalIDs.first == ExternalID(provider: .plex, value: "movie/5d776c6fad5437001f7be040"))
        #expect(item.year == 2022)
        #expect(item.duration == 10571.582)
        #expect(item.genres == ["Action", "Mystery", "Crime", "Thriller"])
        #expect(item.cast.count == 86)
        #expect(item.cast.first?.name == "Robert Pattinson")
        #expect(item.externalIDs.dropFirst().map(\.description) == ["imdb://tt1877830", "tmdb://414906", "tvdb://15778"])
        #expect(item.releaseDate == CalendarDate(year: 2022, month: 3, day: 1))

        #expect(detail.markers == [Marker(kind: .credits, start: 10022.424, end: 10571.582, isFinal: true)])
        #expect(detail.chapters.count == 18)
        #expect(detail.chapters.first?.start == 0)

        let version = try #require(item.media.first)
        #expect(version.videoCodec == "hevc")
        #expect(version.audioCodec == "aac")
        #expect(version.container == "mkv")
        #expect(version.audioChannels == 8)
        #expect(version.width == 1920 && version.height == 804, "scope 2.39:1; Plex calls this \"1080\"")
        let part = try #require(version.parts.first)
        #expect(part.key == "/library/parts/5669/1790382169/file.mkv")
        #expect(part.size == 7_576_047_910)

        let streams = part.streams
        #expect(streams.filter { $0.kind == .video }.count == 1)
        #expect(streams.filter { $0.kind == .audio }.map(\.audioChannelLayout) == ["7.1"])
        let subtitles = streams.filter { $0.kind == .subtitle }
        #expect(subtitles.count == 9)
        let sidecar = try #require(subtitles.first { $0.isExternal })
        #expect(sidecar.key == "/library/streams/24332")
        #expect(sidecar.format == "srt")
        #expect(sidecar.index == nil)
        #expect(sidecar.selected)
        #expect(streams.first { $0.kind == .video }?.isDefault == true)
    }

    @Test func showsSeasonsAndEpisodes() throws {
        let shows = try metadata("shows-page.json")
        #expect(shows.map(\.type) == [.show, .show])
        #expect(shows.first?.childCount == 1)
        #expect(shows.first?.leafCount == 2)

        let seasons = try metadata("show-children.json")
        #expect(seasons.map(\.type) == [.season])
        #expect(seasons.first?.parentID == ItemID(serverID: "machine-1", key: "3847"))

        let episodes = try metadata("season-children.json")
        #expect(episodes.map(\.id.key) == ["3850", "3849"])
        #expect(episodes.map(\.index) == [1, 4])
        #expect(episodes.allSatisfy { $0.type == .episode && $0.grandparentID?.key == "3847" && $0.parentIndex == 1 })
    }

    @Test func episodeDetailWithoutChapters() throws {
        let detail = try detail("episode-detail.json")
        #expect(detail.markers.map(\.kind) == [.credits])
        #expect(detail.chapters.isEmpty, "no chapters is normal, not an error")
    }

    @Test func resourcesBecomeServers() throws {
        let resources = try PlexAccountAPI.decoder.decode([Failable<ResourceDTO>].self, from: PlexFixtures.data("plextv/resources.json"))
        let servers = resources.compactValues().compactMap(\.server)
        let server = try #require(servers.first)
        #expect(servers.count == 1)
        #expect(server.id == "REDACTED-clientIdentifier-1")
        #expect(server.owned)
        #expect(server.accessToken == "REDACTED-TOKEN")
        #expect(server.backend == .plex)
        #expect(server.connections.map(\.local) == [false, true])
        #expect(server.connections.first?.uri.absoluteString == "https://host-1.example.com:443")
    }

    @Test func malformedItemIsSkippedNotFatal() throws {
        let json = #"{"MediaContainer":{"size":2,"Metadata":[{"ratingKey":"1","type":"movie","title":"Good"},{"ratingKey":7}]}}"#
        let response = try JSONDecoder().decode(ContainerResponse<MetadataContainer>.self, from: Data(json.utf8))
        #expect(response.MediaContainer.Metadata?.count == 2)
        #expect(response.MediaContainer.Metadata?.compactValues().map(\.ratingKey) == ["1"])
    }
}
