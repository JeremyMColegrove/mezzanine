import Foundation

/// Identifies an item across servers: rating keys are only unique within one server.
public struct ItemID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let serverID: String
    public let ratingKey: String

    public init(serverID: String, ratingKey: String) {
        self.serverID = serverID
        self.ratingKey = ratingKey
    }

    public var description: String { "\(serverID)/\(ratingKey)" }
}

public enum ItemType: Hashable, Sendable, Codable {
    case movie, show, season, episode, artist, album, track
    case other(String)

    /// The numeric type Plex uses in `type=` filters.
    public var plexTypeNumber: Int? {
        switch self {
        case .movie: 1
        case .show: 2
        case .season: 3
        case .episode: 4
        case .artist: 8
        case .album: 9
        case .track: 10
        case .other: nil
        }
    }

    init(plexType: String?) {
        switch plexType {
        case "movie": self = .movie
        case "show": self = .show
        case "season": self = .season
        case "episode": self = .episode
        case "artist": self = .artist
        case "album": self = .album
        case "track": self = .track
        default: self = .other(plexType ?? "unknown")
        }
    }
}

/// A library section on one server.
public struct Library: Sendable, Equatable, Identifiable, Codable {
    public let id: String          // section key, e.g. "2"
    public let serverID: String
    public let title: String
    /// The section's content type: movie, show, artist (music), photo…
    public let type: ItemType
    public let updatedAt: Date?

    public init(id: String, serverID: String, title: String, type: ItemType, updatedAt: Date?) {
        self.id = id
        self.serverID = serverID
        self.title = title
        self.type = type
        self.updatedAt = updatedAt
    }
}

public struct Person: Sendable, Equatable, Codable {
    public let name: String
    /// Character name for cast members.
    public let role: String?
    public let thumb: String?
}

/// A movie, show, season, episode, artist, album or track as listed by Plex.
public struct MediaItem: Sendable, Equatable, Identifiable, Codable {
    public let id: ItemID
    public let type: ItemType
    public let title: String
    public var titleSort: String?
    public var originalTitle: String?
    public var summary: String?
    public var year: Int?
    /// Plex's agent GUID, e.g. "plex://movie/5d77…". The same title on two servers shares it.
    public var guid: String?
    public var thumb: String?
    public var art: String?
    public var duration: TimeInterval?
    public var addedAt: Date?
    public var updatedAt: Date?
    public var originallyAvailableAt: String?
    public var contentRating: String?
    public var rating: Double?
    public var audienceRating: Double?
    public var studio: String?

    // Watch state
    public var viewCount: Int?
    public var viewOffset: TimeInterval?
    public var lastViewedAt: Date?

    // Hierarchy (seasons, episodes, albums, tracks)
    public var index: Int?
    public var parentIndex: Int?
    public var parentRatingKey: String?
    public var grandparentRatingKey: String?
    public var parentTitle: String?
    public var grandparentTitle: String?
    public var grandparentThumb: String?
    public var leafCount: Int?
    public var viewedLeafCount: Int?
    public var childCount: Int?

    // Tags
    public var genres: [String] = []
    public var directors: [String] = []
    public var writers: [String] = []
    public var countries: [String] = []
    public var collections: [String] = []
    public var cast: [Person] = []

    public var media: [MediaVersion] = []

    public init(id: ItemID, type: ItemType, title: String) {
        self.id = id
        self.type = type
        self.title = title
    }

    public var isWatched: Bool { (viewCount ?? 0) > 0 }
}

/// One version of an item (e.g. 4K and 1080p copies of the same movie).
public struct MediaVersion: Sendable, Equatable, Codable {
    public let id: Int
    public var duration: TimeInterval?
    public var bitrate: Int?
    public var width: Int?
    public var height: Int?
    public var aspectRatio: Double?
    public var container: String?
    public var videoCodec: String?
    public var videoProfile: String?
    public var videoResolution: String?
    public var videoFrameRate: String?
    public var audioCodec: String?
    public var audioChannels: Int?
    public var parts: [MediaPart] = []
}

/// A file. Direct play streams `key`.
public struct MediaPart: Sendable, Equatable, Codable {
    public let id: Int
    /// Server path of the file, e.g. "/library/parts/5669/1790382169/file.mkv".
    public let key: String
    public var duration: TimeInterval?
    public var size: Int64?
    public var container: String?
    public var file: String?
    /// Only filled in by item detail.
    public var streams: [MediaStream] = []
}

public struct MediaStream: Sendable, Equatable, Codable {
    public enum Kind: Sendable, Equatable, Codable {
        case video, audio, subtitle, other(Int)

        init(plexStreamType: Int) {
            switch plexStreamType {
            case 1: self = .video
            case 2: self = .audio
            case 3: self = .subtitle
            default: self = .other(plexStreamType)
            }
        }
    }

    public let id: Int
    public let kind: Kind
    public var codec: String?
    /// Position in the file. Nil for sidecar (external) subtitles.
    public var index: Int?
    public var language: String?
    public var languageCode: String?   // ISO 639-2, e.g. "eng"
    public var languageTag: String?    // BCP 47, e.g. "en"
    public var title: String?
    public var displayTitle: String?
    public var extendedDisplayTitle: String?
    public var selected = false
    public var isDefault = false
    public var forced = false
    public var channels: Int?
    public var audioChannelLayout: String?
    public var bitDepth: Int?
    public var colorPrimaries: String?
    public var colorTrc: String?
    public var profile: String?
    /// Set for sidecar subtitles: download path, e.g. "/library/streams/24332".
    public var key: String?
    /// Sidecar subtitle format, e.g. "srt".
    public var format: String?

    public var isExternal: Bool { key != nil }
}

public struct Marker: Sendable, Equatable, Codable {
    public enum Kind: Sendable, Equatable, Codable {
        case intro, credits, commercial, other(String)
    }

    public let kind: Kind
    public let start: TimeInterval
    public let end: TimeInterval
    /// For credits: true when they run to the end of the file.
    public let isFinal: Bool
}

public struct Chapter: Sendable, Equatable, Codable {
    public let index: Int
    public let start: TimeInterval
    public let end: TimeInterval
    public let thumb: String?
}

/// Everything about one item: the listing fields plus streams, markers, chapters and external IDs.
/// Absent markers are normal: Plex only creates them when it has analysed the media (Plex Pass).
public struct MediaItemDetail: Sendable, Equatable, Codable {
    public var item: MediaItem
    public var markers: [Marker] = []
    public var chapters: [Chapter] = []
    /// e.g. ["imdb://tt1877830", "tmdb://414906", "tvdb://…"]
    public var externalIDs: [String] = []
}

/// Progress report for `/:/timeline`.
public struct TimelineEvent: Sendable, Equatable {
    public enum State: String, Sendable { case playing, paused, stopped, buffering }

    public let item: ItemID
    public let state: State
    public let time: TimeInterval
    public let duration: TimeInterval

    public init(item: ItemID, state: State, time: TimeInterval, duration: TimeInterval) {
        self.item = item
        self.state = state
        self.time = time
        self.duration = duration
    }
}
