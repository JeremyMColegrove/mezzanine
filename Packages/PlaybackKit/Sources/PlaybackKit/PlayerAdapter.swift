import Foundation
import MediaCore

/// Identifies a track within one loaded source. Only meaningful to the engine that issued it.
public struct TrackID: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// An audio or subtitle track the player can switch to.
public struct Track: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case audio, subtitle }

    public let id: TrackID
    public let kind: Kind
    /// BCP 47 or ISO 639-2, as the file or server reports it.
    public var language: String?
    public var title: String?
    public var codec: String?
    public var isDefault = false
    /// A sidecar subtitle file rather than a track inside the media file.
    public var isExternal = false

    public init(id: TrackID, kind: Kind, language: String? = nil, title: String? = nil, codec: String? = nil,
                isDefault: Bool = false, isExternal: Bool = false) {
        self.id = id
        self.kind = kind
        self.language = language
        self.title = title
        self.codec = codec
        self.isDefault = isDefault
        self.isExternal = isExternal
    }
}

/// A subtitle file served next to the media (a sidecar). Engines download it themselves.
public struct SidecarSubtitle: Sendable, Equatable {
    /// The backend's stream ID: becomes the track's `TrackID` ("sidecar-<id>").
    public let id: String
    public let url: URL
    /// "srt", "vtt", "ass"…
    public let format: String
    public var language: String?
    public var title: String?

    public init(id: String, url: URL, format: String, language: String? = nil, title: String? = nil) {
        self.id = id
        self.url = url
        self.format = format.lowercased()
        self.language = language
        self.title = title
    }

    public var trackID: TrackID { TrackID(rawValue: "sidecar-\(id)") }
}

/// Everything an engine needs to play one file.
public struct PlayerSource: Sendable, Equatable {
    public var source: PlaybackSource
    public var sidecarSubtitles: [SidecarSubtitle]
    /// How to play it (Dolby Vision handling, HEVC level…). Engines that need it (the native engine)
    /// use sensible defaults without one.
    public var plan: PlaybackPlan?

    public init(source: PlaybackSource, sidecarSubtitles: [SidecarSubtitle] = [], plan: PlaybackPlan? = nil) {
        self.source = source
        self.sidecarSubtitles = sidecarSubtitles
        self.plan = plan
    }

    public init(url: URL, sidecarSubtitles: [SidecarSubtitle] = [], plan: PlaybackPlan? = nil) {
        self.init(source: PlaybackSource(url: url), sidecarSubtitles: sidecarSubtitles, plan: plan)
    }
}

public enum PlayerState: Sendable, Equatable {
    case idle, loading, playing, paused, buffering, ended
    case failed(PlaybackError)
}

/// Why playback failed. Engines map their own errors to these.
public enum PlaybackError: Error, Sendable, Equatable {
    /// The file couldn't be opened: missing, refused, or not media.
    case cannotOpen(String)
    /// The engine can't play this format (it shouldn't have been chosen for it).
    case unsupported(String)
    /// The stream broke off while playing.
    case network(String)
    case engine(String)
}

public enum PlayerEvent: Sendable, Equatable {
    case state(PlayerState)
    case time(TimeInterval)
    case duration(TimeInterval)
    case tracksChanged
    /// The subtitle text to show now; nil clears it. Only from engines that leave subtitle drawing
    /// to the app (`drawsSubtitles == false`).
    case subtitle(SubtitleText?)
    /// A seek finished; the time is where playback resumed.
    case seeked(TimeInterval)
}

/// One player engine. Main-actor bound: create, drive and observe it from the UI's actor.
@MainActor
public protocol PlayerAdapter: AnyObject {
    var engine: EngineChoice { get }
    /// Every event, in order. One consumer at a time (the `PlaybackSession`).
    var events: AsyncStream<PlayerEvent> { get }
    var state: PlayerState { get }
    var currentTime: TimeInterval { get }
    var duration: TimeInterval? { get }

    /// Opens `source` and stops paused at `startAt`, ready to play. Throws `PlaybackError`.
    func load(_ source: PlayerSource, startAt: TimeInterval) async throws
    func play()
    func pause()
    /// Returns once the player shows the new position.
    func seek(to time: TimeInterval) async
    func stop()

    var availableAudioTracks: [Track] { get }
    var availableSubtitleTracks: [Track] { get }
    var selectedAudioTrack: TrackID? { get }
    var selectedSubtitleTrack: TrackID? { get }
    func selectAudioTrack(_ id: TrackID?)
    /// nil turns subtitles off.
    /// Sidecars are downloaded on first selection, which can throw `PlaybackError.cannotOpen`.
    func selectSubtitleTrack(_ id: TrackID?) async throws
    /// Positive values show subtitles later.
    func setSubtitleOffset(_ seconds: Double)
    var subtitleOffset: Double { get }
    /// Positive values play audio later. Engines without support ignore it (`supportsAudioDelay`).
    func setAudioDelay(_ seconds: Double)
    var supportsAudioDelay: Bool { get }

    /// True when the engine renders subtitles into the picture itself (MPV); false when the app
    /// draws `currentSubtitle` over the video (AVPlayer, native).
    var drawsSubtitles: Bool { get }
    /// The subtitle text to show now, for engines that don't draw subtitles. For MPV, the text of
    /// the current text subtitle (for tests and accessibility); nil for bitmap subtitles.
    var currentSubtitle: SubtitleText? { get }
}
