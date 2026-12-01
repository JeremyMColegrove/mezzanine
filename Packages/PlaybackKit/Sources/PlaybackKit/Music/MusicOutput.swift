import Foundation
import MediaCore

/// One song for the music engine: where to read it, and what the backend says about it.
public struct MusicTrack: Sendable, Equatable {
    /// The caller's ID for this entry (a queue entry, so the same song twice is told apart).
    public let id: String
    public let url: URL
    public var headers: [String: String]
    /// The backend's duration, until the file says.
    public var duration: TimeInterval?

    public init(id: String, url: URL, headers: [String: String] = [:], duration: TimeInterval? = nil) {
        self.id = id
        self.url = url
        self.headers = headers
        self.duration = duration
    }
}

public enum MusicEvent: Sendable, Equatable {
    case state(PlayerState)
    /// The clock reached this track: it is the one playing now (after a load, a gapless change or
    /// a failed track skipped over).
    case trackStarted(id: String)
    /// A track couldn't be opened or broke off while decoding. The engine carries on with the next
    /// track if it has one, so the caller usually only needs to tell the queue to skip it.
    case trackFailed(id: String, PlaybackError)
}

/// Plays a queue of songs back to back: the current one, and the next one it's told about, joined
/// without a gap. The caller owns the queue; it tells the engine what follows whenever that changes
/// (`setNext`), and hears when a track starts. Main-actor bound.
@MainActor
public protocol MusicOutput: AnyObject {
    /// Every event, in order. One consumer at a time.
    var events: AsyncStream<MusicEvent> { get }
    var state: PlayerState { get }
    /// The track playing (or loading) now.
    var currentTrackID: String? { get }
    /// Seconds into the current track.
    var currentTime: TimeInterval { get }
    /// The current track's length: the file's once open, else the backend's.
    var duration: TimeInterval? { get }
    /// The current file's format, for display ("FLAC · 24-bit/96 kHz"); nil before it opens.
    var format: MusicFormat? { get }
    /// 0…1, applied at the output (for fading out; the user's own volume is the system's).
    var volume: Float { get set }

    /// Starts `track` at `startAt` (a new album, a skip, a seek), dropping what was queued. Plays
    /// once enough is buffered if `play`, else stays paused there.
    func load(_ track: MusicTrack, startAt: TimeInterval, play: Bool)
    /// What follows the current track; nil: nothing (the queue ends). May be called at any time; a
    /// change after the engine has begun the old next is handled (its queued audio is dropped).
    func setNext(_ track: MusicTrack?)
    func play()
    func pause()
    func seek(to time: TimeInterval)
    /// Stops and lets the output go.
    func stop()
}

/// What the playing file is, from its own headers.
public struct MusicFormat: Sendable, Equatable {
    public let codec: String
    public let sampleRate: Int
    /// Bits per sample where the codec stores them (FLAC, ALAC, PCM); nil for lossy codecs.
    public let bitDepth: Int?
    public let channels: Int

    public init(codec: String, sampleRate: Int, bitDepth: Int?, channels: Int) {
        self.codec = codec
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
    }

    public var isLossless: Bool {
        ["flac", "alac", "wavpack", "ape", "tta", "mlp", "truehd"].contains(codec) || codec.hasPrefix("pcm")
    }
}
