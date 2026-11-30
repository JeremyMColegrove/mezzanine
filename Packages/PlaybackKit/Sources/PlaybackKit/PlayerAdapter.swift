#if os(tvOS)
import AVFoundation
#endif
import Foundation
import MediaCore
import QuartzCore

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
    /// The picture's width ÷ height, from the backend. MPV shapes its video layer to it, so a
    /// window of the same shape shows the picture edge to edge.
    public var videoAspectRatio: Double?
    /// A server conversion: the engine waits for it to open as long as it takes (the server may be
    /// slow to start converting), failing only on an actual error, never on a deadline.
    public var isServerConversion: Bool

    public init(source: PlaybackSource, sidecarSubtitles: [SidecarSubtitle] = [], plan: PlaybackPlan? = nil,
                videoAspectRatio: Double? = nil, isServerConversion: Bool = false) {
        self.source = source
        self.sidecarSubtitles = sidecarSubtitles
        self.plan = plan
        self.videoAspectRatio = videoAspectRatio
        self.isServerConversion = isServerConversion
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
    /// How text subtitles look, for engines that draw them (`drawsSubtitles`); others ignore it
    /// (the app draws their text in this style).
    func setSubtitleStyle(_ style: SubtitleStyle)
    /// The size in pixels the picture has on screen, for engines that draw subtitles as pictures
    /// at that size (native libass: sharp at any window size). Others ignore it.
    func setSubtitleCanvasSize(_ pixels: CGSize)
    /// Stop (true) or resume reading ahead over the network while another stream opens, so they
    /// don't share the bandwidth. Data playback needs is still fetched. Engines without control ignore it.
    func holdReadAhead(_ held: Bool)

    /// How many seconds to buffer ahead over the network; nil: the engine's own (deep) amount.
    /// Kept for later loads. Engines without control ignore it.
    func setForwardBuffer(_ seconds: TimeInterval?)

    /// Plays now with what is buffered, without the engine's usual wait to judge the buffer
    /// (AVPlayer's stall avoidance). For a handover to a stream that loaded ahead at the point.
    func playImmediately()

    // Quality handover: the new stream plays underneath, muted, until it is in step with the old
    // one, then takes over picture and sound at once (`QualitySwitcher.handOver`).

    /// The position right now, read from the engine's clock rather than the last time event:
    /// for lining two streams up to the frame.
    var preciseTime: TimeInterval { get }
    /// Gets ready to start the moment it's told to play (AVPlayer prerolls). Paused, loaded.
    func prepareToPlay() async
    /// Silences the sound without touching the user's settings: a stream taking over is muted
    /// until it is in step, the one it replaces from then until it stops.
    func setHandoverMuted(_ muted: Bool)
    /// Plays at `rate` (close to 1) to catch up with another stream or let it catch up; 1 again
    /// afterwards. Returns false when the engine can't (then it plays on at 1).
    func setCatchUpRate(_ rate: Double) -> Bool
    /// Where the clock will be (its media time) at `hostTime`, a time on the host clock in seconds
    /// (`CACurrentMediaTime`, a display refresh's `targetTimestamp`): two streams read for the same
    /// instant, to line them up and cut between them on a frame boundary. nil when it can't tell.
    func mediaTime(atHostTime hostTime: TimeInterval) -> TimeInterval?
    /// How long one frame of the picture lasts, once loaded; nil unknown.
    var frameDuration: TimeInterval? { get }
    /// Starts playing from where it is paused (loaded, prerolled) at exactly `hostTime` on the host
    /// clock, so a stream taking over starts in step with the playing one rather than being nudged
    /// there. Returns false when it can't (it hasn't started then).
    func play(atHostTime hostTime: TimeInterval) -> Bool

    /// True when the engine renders subtitles into the picture itself (MPV); false when the app
    /// draws `currentSubtitle` over the video (AVPlayer, native).
    var drawsSubtitles: Bool { get }
    /// The subtitle text to show now, for engines that don't draw subtitles. For MPV, the text of
    /// the current text subtitle (for tests and accessibility); nil for bitmap subtitles.
    var currentSubtitle: SubtitleText? { get }

    /// The layer the engine draws the picture into. The player view adds it as a sublayer and keeps
    /// it sized to the view (`VideoLayout.apply`). nil when the engine has no video output (tests).
    var videoLayer: CALayer? { get }
    /// Call when `videoLayer` has been added to a window. Engines that can't draw outside a window
    /// (the native engine) re-show the current frame.
    func videoLayerDidMoveToWindow() async

    /// Engine facts for the stats overlay (decoder, outputs, buffer), read when shown.
    var diagnostics: [(label: String, value: String)] { get }
    /// Bits per second the engine is reading from the network now; nil when it can't tell.
    var networkSpeed: Double? { get }
    /// Seconds of playback the engine has downloaded ahead of the position (`.infinity` once it
    /// has the whole rest of the file); nil when it can't tell.
    var bufferedAhead: TimeInterval? { get }
    /// The engine's own recent log lines, newest last (Debug diagnostics).
    var engineLog: [String] { get }
    /// The chapters in the file itself, with the names its container gives them (Matroska and MP4
    /// chapter titles), in order. Available once loaded; empty when the file has none or the
    /// engine can't tell (a server conversion has none).
    var chapters: [Chapter] { get }

    #if os(tvOS)
    /// Frame rate and dynamic range for the TV while this video plays (from the plan), for the app to
    /// set as its window's `avDisplayManager.preferredDisplayCriteria`; nil: leave the display alone.
    /// Available once loaded.
    var displayCriteria: AVDisplayCriteria? { get }
    #endif
}

public extension PlayerAdapter {
    func setSubtitleStyle(_ style: SubtitleStyle) {}
    func setSubtitleCanvasSize(_ pixels: CGSize) {}
    func holdReadAhead(_ held: Bool) {}
    func setForwardBuffer(_ seconds: TimeInterval?) {}
    func playImmediately() { play() }
    var preciseTime: TimeInterval { currentTime }
    func prepareToPlay() async {}
    func setHandoverMuted(_ muted: Bool) {}
    func setCatchUpRate(_ rate: Double) -> Bool { false }
    func mediaTime(atHostTime hostTime: TimeInterval) -> TimeInterval? { nil }
    var frameDuration: TimeInterval? { nil }
    func play(atHostTime hostTime: TimeInterval) -> Bool { false }
    var videoLayer: CALayer? { nil }
    func videoLayerDidMoveToWindow() async {}
    var diagnostics: [(label: String, value: String)] { [] }
    var networkSpeed: Double? { nil }
    var bufferedAhead: TimeInterval? { nil }
    var engineLog: [String] { [] }
    var chapters: [Chapter] { [] }
    #if os(tvOS)
    var displayCriteria: AVDisplayCriteria? { nil }
    #endif
}

/// Sizing for an engine's `videoLayer` inside the player view.
public enum VideoLayout {
    /// Fills `bounds` (the engines letterbox themselves) at the screen's `scale`. MPV's Metal
    /// layer keeps its fixed size (mpv never follows size changes): it's scaled with a transform
    /// to the largest rect of its shape that fits, centred; the view's black shows around it.
    @MainActor
    public static func apply(_ layer: CALayer, bounds: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if layer is CAMetalLayer, layer.bounds.width > 0, layer.bounds.height > 0 {
            let fitted = aspectFit(layer.bounds.size, in: bounds)
            let factor = fitted.width / layer.bounds.width
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: fitted.midX, y: fitted.midY)
            layer.setAffineTransform(CGAffineTransform(scaleX: factor, y: factor))
        } else {
            layer.contentsScale = scale
            layer.frame = bounds
        }
        CATransaction.commit()
    }

    static func aspectFit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return bounds }
        let factor = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * factor, height: size.height * factor)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }
}
