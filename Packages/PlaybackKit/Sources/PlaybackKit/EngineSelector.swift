import Foundation
import MediaCore

public enum EngineChoice: String, Sendable, Equatable, CaseIterable {
    /// Apple's player: native Dolby Vision output, Atmos passthrough, picture-in-picture, AirPlay.
    case avPlayer
    /// libmpv: every other format.
    case mpv
}

/// What this device's AVPlayer can decode beyond the baseline (H.264, HEVC).
public struct DeviceCapabilities: Sendable, Equatable {
    /// AV1 needs a hardware decoder (Apple silicon M3 / A17 Pro and later).
    public var decodesAV1: Bool

    public init(decodesAV1: Bool = false) {
        self.decodesAV1 = decodesAV1
    }
}

/// Picks the engine for one file. A pure function of the file's container, video and chosen audio
/// track: **the subtitle is never an input** (owner decision, docs/decisions.md "M3"), so turning
/// subtitles on can't move a Dolby Vision or Atmos file off AVPlayer.
///
/// AVPlayer when all of these hold, otherwise MPV:
/// - container MP4, MOV or M4V;
/// - one video stream: H.264 (8-bit), HEVC tagged `hvc1`/`dvh1` (including HDR10, HDR10+, Dolby
///   Vision profiles 5 and 8), or AV1 when the device decodes it in hardware;
/// - the audio track to play is AAC, AC3, EAC3, ALAC or MP3 (or there is none).
/// Unknown or missing values choose MPV.
public enum EngineSelector {
    static let avPlayerContainers: Set<String> = ["mp4", "mov", "m4v"]
    static let avPlayerAudio: Set<String> = ["aac", "ac3", "eac3", "alac", "mp3"]
    /// Sample-entry tags AVPlayer accepts for HEVC in MP4. `hev1`/`dvhe` (parameter sets in-band) it rejects.
    static let avPlayerHEVCTags: Set<String> = ["hvc1", "dvh1"]
    static let avPlayerDolbyVisionProfiles: Set<Int> = [5, 8]

    public static func choose(version: MediaVersion, part: MediaPart, audio: MediaStream?,
                              device: DeviceCapabilities = DeviceCapabilities()) -> EngineChoice {
        guard let container = (part.container ?? version.container)?.lowercased(),
              avPlayerContainers.contains(container) else { return .mpv }
        let videos = part.streams.filter { $0.kind == .video }
        guard videos.count == 1, let video = videos.first, avPlayerPlays(video: video, device: device) else { return .mpv }
        if let audio, !avPlayerPlays(audio: audio) { return .mpv }
        return .avPlayer
    }

    static func avPlayerPlays(video: MediaStream, device: DeviceCapabilities) -> Bool {
        switch video.codec?.lowercased() {
        case "h264":
            // VideoToolbox decodes 8-bit H.264 only; "high 10" needs software decoding.
            return (video.bitDepth ?? 8) <= 8
        case "hevc":
            guard let tag = video.codecTag?.lowercased(), avPlayerHEVCTags.contains(tag) else { return false }
            if case let .dolbyVision(profile) = video.dynamicRange {
                return profile.map(avPlayerDolbyVisionProfiles.contains) ?? false
            }
            return true
        case "av1":
            return device.decodesAV1
        default:
            return false
        }
    }

    public static func avPlayerPlays(audio: MediaStream) -> Bool {
        audio.codec.map { avPlayerAudio.contains($0.lowercased()) } ?? false
    }

    /// Whether `engine` can play `audio`. Choosing a track it can't play means reloading in the other engine.
    public static func engine(_ engine: EngineChoice, plays audio: MediaStream) -> Bool {
        engine == .mpv || avPlayerPlays(audio: audio)
    }
}

/// Which subtitles are offered for a file. With AVPlayer the app draws subtitles itself, so only
/// text formats it can parse are offered; PGS, VobSub and ASS are left out entirely rather than
/// switching engines (owner decision). MPV renders every format itself.
public enum SubtitlePolicy {
    /// Sidecar formats the app parses (`SubtitleParser`).
    static let drawableSidecarFormats: Set<String> = ["srt", "subrip", "vtt", "webvtt"]
    /// Embedded text formats AVPlayer delivers to `AVPlayerItemLegibleOutput`.
    static let drawableEmbeddedCodecs: Set<String> = ["mov_text", "tx3g", "webvtt", "wvtt", "eia_608", "eia_708", "c608", "c708"]

    public static func isOffered(_ stream: MediaStream, on engine: EngineChoice) -> Bool {
        guard stream.kind == .subtitle else { return false }
        guard engine == .avPlayer else { return true }
        if stream.isExternal {
            return (stream.format ?? stream.codec).map { drawableSidecarFormats.contains($0.lowercased()) } ?? false
        }
        return stream.codec.map { drawableEmbeddedCodecs.contains($0.lowercased()) } ?? false
    }

    public static func isOffered(_ sidecar: SidecarSubtitle, on engine: EngineChoice) -> Bool {
        engine == .mpv || drawableSidecarFormats.contains(sidecar.format)
    }
}
