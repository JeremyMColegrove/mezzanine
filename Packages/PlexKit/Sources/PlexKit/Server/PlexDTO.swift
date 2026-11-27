import Foundation

// Wire formats, exactly as Plex returns them (verified against a real server: see
// docs/plex-api-notes.md). Everything is optional so missing fields never fail a decode.
// These types stay internal: other modules see the models in Models/.

struct ContainerResponse<Content: Decodable>: Decodable {
    let MediaContainer: Content
}

struct MetadataContainer: Decodable {
    let size: Int?
    let totalSize: Int?
    let offset: Int?
    let Metadata: [Failable<MetadataDTO>]?
}

struct DirectoryContainer: Decodable {
    let Directory: [Failable<DirectoryDTO>]?
}

struct IdentityDTO: Decodable {
    let machineIdentifier: String?
    let version: String?
}

struct DirectoryDTO: Decodable {
    let key: String
    let type: String?
    let title: String?
    let updatedAt: Int?
}

struct TagDTO: Decodable {
    let tag: String?
}

struct RoleDTO: Decodable {
    let tag: String?
    let role: String?
    let thumb: String?
}

struct GuidDTO: Decodable {
    let id: String?
}

struct MarkerDTO: Decodable {
    let type: String?
    let startTimeOffset: Int?
    let endTimeOffset: Int?
    let final: Bool?
}

struct ChapterDTO: Decodable {
    let index: Int?
    let startTimeOffset: Int?
    let endTimeOffset: Int?
    let thumb: String?
}

struct StreamDTO: Decodable {
    let id: Int
    let streamType: Int
    let codec: String?
    let index: Int?
    let language: String?
    let languageCode: String?
    let languageTag: String?
    let title: String?
    let displayTitle: String?
    let extendedDisplayTitle: String?
    let selected: Bool?
    let isDefault: Bool?
    let forced: Bool?
    let channels: Int?
    let audioChannelLayout: String?
    let bitDepth: Int?
    let colorPrimaries: String?
    let colorTrc: String?
    let profile: String?
    let key: String?
    let format: String?

    enum CodingKeys: String, CodingKey {
        case id, streamType, codec, index, language, languageCode, languageTag, title, displayTitle,
             extendedDisplayTitle, selected, forced, channels, audioChannelLayout, bitDepth,
             colorPrimaries, colorTrc, profile, key, format
        case isDefault = "default"
    }
}

struct PartDTO: Decodable {
    let id: Int
    let key: String
    let duration: Int?
    let size: Int64?
    let container: String?
    let file: String?
    let Stream: [Failable<StreamDTO>]?
}

struct MediaDTO: Decodable {
    let id: Int
    let duration: Int?
    let bitrate: Int?
    let width: Int?
    let height: Int?
    let aspectRatio: Double?
    let container: String?
    let videoCodec: String?
    let videoProfile: String?
    let videoResolution: String?
    let videoFrameRate: String?
    let audioCodec: String?
    let audioChannels: Int?
    let Part: [Failable<PartDTO>]?
}

struct MetadataDTO: Decodable {
    let ratingKey: String
    let type: String?
    let title: String?
    let titleSort: String?
    let originalTitle: String?
    let summary: String?
    let year: Int?
    let guid: String?
    let thumb: String?
    let art: String?
    let duration: Int?
    let addedAt: Int?
    let updatedAt: Int?
    let originallyAvailableAt: String?
    let contentRating: String?
    let rating: Double?
    let audienceRating: Double?
    let studio: String?
    let viewCount: Int?
    let viewOffset: Int?
    let lastViewedAt: Int?
    let index: Int?
    let parentIndex: Int?
    let parentRatingKey: String?
    let grandparentRatingKey: String?
    let parentTitle: String?
    let grandparentTitle: String?
    let grandparentThumb: String?
    let leafCount: Int?
    let viewedLeafCount: Int?
    let childCount: Int?
    let Genre: [Failable<TagDTO>]?
    let Director: [Failable<TagDTO>]?
    let Writer: [Failable<TagDTO>]?
    let Country: [Failable<TagDTO>]?
    let Collection: [Failable<TagDTO>]?
    let Role: [Failable<RoleDTO>]?
    let Media: [Failable<MediaDTO>]?
    let Marker: [Failable<MarkerDTO>]?
    let Chapter: [Failable<ChapterDTO>]?
    let Guid: [Failable<GuidDTO>]?
}

// MARK: - Mapping

extension DirectoryDTO {
    func library(serverID: String) -> Library {
        Library(id: key, serverID: serverID, title: title ?? "Untitled", type: ItemType(plexType: type),
                updatedAt: Date(plexSeconds: updatedAt))
    }
}

private func tags(_ list: [Failable<TagDTO>]?) -> [String] {
    (list ?? []).compactValues().compactMap(\.tag)
}

extension MetadataDTO {
    func item(serverID: String) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: serverID, ratingKey: ratingKey), type: ItemType(plexType: type),
                             title: title ?? "Untitled")
        item.titleSort = titleSort
        item.originalTitle = originalTitle
        item.summary = summary
        item.year = year
        item.guid = guid
        item.thumb = thumb
        item.art = art
        item.duration = TimeInterval(plexMilliseconds: duration)
        item.addedAt = Date(plexSeconds: addedAt)
        item.updatedAt = Date(plexSeconds: updatedAt)
        item.originallyAvailableAt = originallyAvailableAt
        item.contentRating = contentRating
        item.rating = rating
        item.audienceRating = audienceRating
        item.studio = studio
        item.viewCount = viewCount
        item.viewOffset = TimeInterval(plexMilliseconds: viewOffset)
        item.lastViewedAt = Date(plexSeconds: lastViewedAt)
        item.index = index
        item.parentIndex = parentIndex
        item.parentRatingKey = parentRatingKey
        item.grandparentRatingKey = grandparentRatingKey
        item.parentTitle = parentTitle
        item.grandparentTitle = grandparentTitle
        item.grandparentThumb = grandparentThumb
        item.leafCount = leafCount
        item.viewedLeafCount = viewedLeafCount
        item.childCount = childCount
        item.genres = tags(Genre)
        item.directors = tags(Director)
        item.writers = tags(Writer)
        item.countries = tags(Country)
        item.collections = tags(Collection)
        item.cast = (Role ?? []).compactValues().compactMap { role in
            role.tag.map { Person(name: $0, role: role.role, thumb: role.thumb) }
        }
        item.media = (Media ?? []).compactValues().map(\.version)
        return item
    }

    func detail(serverID: String) -> MediaItemDetail {
        var detail = MediaItemDetail(item: item(serverID: serverID))
        detail.markers = (Marker ?? []).compactValues().compactMap(\.marker)
        detail.chapters = (Chapter ?? []).compactValues().enumerated().compactMap { offset, chapter in
            chapter.chapter(fallbackIndex: offset + 1)
        }
        detail.externalIDs = (Guid ?? []).compactValues().compactMap(\.id)
        return detail
    }
}

extension MediaDTO {
    var version: MediaVersion {
        var version = MediaVersion(id: id)
        version.duration = TimeInterval(plexMilliseconds: duration)
        version.bitrate = bitrate
        version.width = width
        version.height = height
        version.aspectRatio = aspectRatio
        version.container = container
        version.videoCodec = videoCodec
        version.videoProfile = videoProfile
        version.videoResolution = videoResolution
        version.videoFrameRate = videoFrameRate
        version.audioCodec = audioCodec
        version.audioChannels = audioChannels
        version.parts = (Part ?? []).compactValues().map(\.part)
        return version
    }
}

extension PartDTO {
    var part: MediaPart {
        var part = MediaPart(id: id, key: key)
        part.duration = TimeInterval(plexMilliseconds: duration)
        part.size = size
        part.container = container
        part.file = file
        part.streams = (Stream ?? []).compactValues().map(\.stream)
        return part
    }
}

extension StreamDTO {
    var stream: MediaStream {
        var stream = MediaStream(id: id, kind: MediaStream.Kind(plexStreamType: streamType))
        stream.codec = codec
        stream.index = index
        stream.language = language
        stream.languageCode = languageCode
        stream.languageTag = languageTag
        stream.title = title
        stream.displayTitle = displayTitle
        stream.extendedDisplayTitle = extendedDisplayTitle
        stream.selected = selected ?? false
        stream.isDefault = isDefault ?? false
        stream.forced = forced ?? false
        stream.channels = channels
        stream.audioChannelLayout = audioChannelLayout
        stream.bitDepth = bitDepth
        stream.colorPrimaries = colorPrimaries
        stream.colorTrc = colorTrc
        stream.profile = profile
        stream.key = key
        stream.format = format
        return stream
    }
}

extension MarkerDTO {
    var marker: Marker? {
        guard let start = TimeInterval(plexMilliseconds: startTimeOffset),
              let end = TimeInterval(plexMilliseconds: endTimeOffset) else { return nil }
        let kind: Marker.Kind = switch type {
        case "intro": .intro
        case "credits": .credits
        case "commercial": .commercial
        default: .other(type ?? "unknown")
        }
        return Marker(kind: kind, start: start, end: end, isFinal: final ?? false)
    }
}

extension ChapterDTO {
    func chapter(fallbackIndex: Int) -> Chapter? {
        guard let start = TimeInterval(plexMilliseconds: startTimeOffset),
              let end = TimeInterval(plexMilliseconds: endTimeOffset) else { return nil }
        return Chapter(index: index ?? fallbackIndex, start: start, end: end, thumb: thumb)
    }
}
