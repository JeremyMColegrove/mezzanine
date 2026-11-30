import Foundation

/// How one file plays on one device. Engines carry it out; they decide nothing themselves.
public struct PlaybackPlan: Sendable, Equatable, Codable {
    public var engine: EngineChoice
    /// Tried in order if `engine` fails to open the file.
    public var fallbacks: [EngineChoice]
    /// Nil when the file has no video stream.
    public var video: VideoPlan?
    /// Nil when the file has no audio stream.
    public var audio: AudioPlan?
    public var subtitles: SubtitlePlan
    /// What the TV should switch to (tvOS with Match Content on). Nil: leave the display alone.
    public var display: DisplayCriteria?
    /// Formats the engine hands to the system compressed, for whichever audio track plays (so a
    /// track switch needs no new plan). Empty: decode everything.
    public var compressedAudio: [PassthroughFormat]
    /// Every compromise, in order: video, audio, then anything else.
    public var notes: [PlanNote]

    public init(engine: EngineChoice, fallbacks: [EngineChoice] = [], video: VideoPlan? = nil, audio: AudioPlan? = nil,
                subtitles: SubtitlePlan = SubtitlePlan(), display: DisplayCriteria? = nil, compressedAudio: [PassthroughFormat] = [],
                notes: [PlanNote] = []) {
        self.engine = engine
        self.fallbacks = fallbacks
        self.video = video
        self.audio = audio
        self.subtitles = subtitles
        self.display = display
        self.compressedAudio = compressedAudio
        self.notes = notes
    }
}

public struct VideoPlan: Sendable, Equatable, Codable {
    public var streamID: String
    public var dolbyVision: DolbyVisionHandling
    /// The picture format sent to the display.
    public var output: VideoSignal
    /// Who compresses the picture to fit the display, when `output` is below the content's format.
    public var toneMapping: ToneMapping?
    /// Steps applied to each decoded picture, in order (native engine only). Empty: the decoder's
    /// pictures go to the display as they are.
    public var processing: [FrameProcessing]

    public init(streamID: String, dolbyVision: DolbyVisionHandling = .none, output: VideoSignal, toneMapping: ToneMapping? = nil,
                processing: [FrameProcessing] = []) {
        self.streamID = streamID
        self.dolbyVision = dolbyVision
        self.output = output
        self.toneMapping = toneMapping
        self.processing = processing
    }

    private enum CodingKeys: String, CodingKey { case streamID, dolbyVision, output, toneMapping, processing }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamID = try container.decode(String.self, forKey: .streamID)
        dolbyVision = try container.decode(DolbyVisionHandling.self, forKey: .dolbyVision)
        output = try container.decode(VideoSignal.self, forKey: .output)
        toneMapping = try container.decodeIfPresent(ToneMapping.self, forKey: .toneMapping)
        processing = try container.decodeIfPresent([FrameProcessing].self, forKey: .processing) ?? []
    }

    /// `processing` is left out when empty, so plans without it read as before (golden files).
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(streamID, forKey: .streamID)
        try container.encode(dolbyVision, forKey: .dolbyVision)
        try container.encode(output, forKey: .output)
        try container.encodeIfPresent(toneMapping, forKey: .toneMapping)
        if !processing.isEmpty { try container.encode(processing, forKey: .processing) }
    }
}

/// One step the native engine applies to every decoded picture before it's shown (upscaling,
/// sharpening, frame interpolation…). Asked for in `PlaybackPreferences.frameProcessing`; the
/// planner keeps the ones that fit the file and the engine (`VideoPlan.processing`).
public enum FrameProcessing: Sendable, Equatable, Hashable, Codable {
    /// Scale the picture up to this many lines before the display does.
    case upscale(toHeight: Int)
    /// 0…1.
    case sharpen(strength: Double)
    /// Make in-between pictures up to this frame rate (smoother motion).
    case interpolate(toFrameRate: Double)

    /// The native engine's stage for this step.
    public var feature: NativeFeature {
        switch self {
        case .upscale: .upscaling
        case .sharpen: .sharpening
        case .interpolate: .frameInterpolation
        }
    }

    public var displayName: String {
        switch self {
        case let .upscale(height): "Upscaling to \(height)p"
        case .sharpen: "Sharpening"
        case let .interpolate(rate): "Motion smoothing to \(rate.formatted(.number.precision(.fractionLength(0...3)))) fps"
        }
    }
}

public enum DolbyVisionHandling: Sendable, Equatable, Codable {
    /// Not a Dolby Vision file.
    case none
    /// Dolby Vision as-is: profile 5 or 8 to the system's Dolby Vision path.
    case native(profile: Int)
    /// Profile 7: RPU converted to 8.1, enhancement layer removed, then the system's Dolby Vision path.
    case convertToProfile8
    /// The base layer only (HDR10, HLG or SDR); the Dolby Vision metadata is ignored.
    case baseLayer
    /// MPV (libplacebo) applies the Dolby Vision metadata itself and tone-maps; the TV never
    /// enters Dolby Vision mode. Correct colours for profile 5, too.
    case mpvToneMapped
}

public enum ToneMapping: String, Sendable, Equatable, Codable {
    /// The system (Apple's video pipeline, or the TV).
    case system
    /// MPV's renderer.
    case mpv
}

public struct AudioPlan: Sendable, Equatable, Codable {
    public enum Mode: Sendable, Equatable, Codable {
        /// Handed to the system compressed. It bitstreams it where the output takes it (the receiver
        /// decodes, Atmos in EAC3 included) and decodes it itself otherwise (spatial audio on headphones).
        case passthrough(PassthroughFormat)
        /// Decoded to PCM with this many channels.
        case decode(channels: Int)
    }

    public var streamID: String
    public var mode: Mode

    public init(streamID: String, mode: Mode) {
        self.streamID = streamID
        self.mode = mode
    }
}

public struct SubtitlePlan: Sendable, Equatable, Codable {
    public enum Renderer: String, Sendable, Equatable, Codable {
        /// The app draws the text over the video.
        case overlayText
        /// libass renders ASS/SSA styling to bitmaps the app draws over the video (native engine).
        case libass
        /// PGS/VobSub decoded to bitmaps the app draws, at their own positions (native engine).
        case overlayBitmap
        /// The engine renders subtitles into the picture itself (MPV).
        case engine
    }

    /// The subtitle to show; nil: off.
    public var streamID: String?
    public var renderer: Renderer?
    /// Every subtitle stream this engine can show (`MediaStream.id`s, file order). Others are hidden.
    public var offered: [String]

    public init(streamID: String? = nil, renderer: Renderer? = nil, offered: [String] = []) {
        self.streamID = streamID
        self.renderer = renderer
        self.offered = offered
    }
}

public struct DisplayCriteria: Sendable, Equatable, Codable {
    /// Frames per second to match, as the server reports it; nil: unknown, or not matched.
    public var frameRate: Double?
    /// Dynamic range to switch to; nil: leave it alone.
    public var signal: VideoSignal?
    /// The user's Match Frame Rate is on. When the server doesn't know the rate (`frameRate` nil),
    /// the engine may use the stream's own; when this is false the refresh rate is left alone.
    public var matchesFrameRate: Bool

    /// - Parameter matchesFrameRate: nil: whenever a rate is given.
    public init(frameRate: Double?, signal: VideoSignal?, matchesFrameRate: Bool? = nil) {
        self.frameRate = frameRate
        self.signal = signal
        self.matchesFrameRate = matchesFrameRate ?? (frameRate != nil)
    }
}

/// A compromise, explained. Shown in the stats overlay and logged.
public enum PlanNote: Sendable, Equatable, Codable {
    public enum DolbyVisionLoss: String, Sendable, Equatable, Codable {
        case displayLacksDolbyVision, deviceLacksDolbyVision, engineCannotOutputDolbyVision, userPrefersBaseLayer
        /// Profiles other than 5, 7 and 8 (and unknown ones): only the base layer is played.
        case profileNotSupported
        /// Profile 7 → 8.1 conversion isn't in this build of the native engine yet.
        case profile7ConversionUnavailable
    }

    public enum AtmosLoss: String, Sendable, Equatable, Codable {
        /// Apple devices can't bitstream TrueHD (or DTS).
        case platformCannotPassthrough
        /// MPV decodes all audio.
        case engineCannotPassthrough
        /// The current output (speakers, headphones without spatial audio) takes PCM only.
        case routeCannotPassthrough
        case passthroughTurnedOff
    }

    /// Dolby Vision isn't shown; the picture is `showing` instead.
    case dolbyVisionNotShown(DolbyVisionLoss, showing: VideoSignal)
    /// Profile 7's enhancement layer was dropped converting to 8.1. `full`: FEL (some detail lost);
    /// false: MEL (nothing lost); nil: not known yet.
    case enhancementLayerDropped(full: Bool?)
    /// The picture is compressed from `from` to fit the display.
    case toneMapped(from: VideoSignal, to: VideoSignal)
    /// HDR10+ dynamic metadata isn't used; static HDR10 is.
    case hdr10PlusShownAsHDR10
    case atmosNotPassedThrough(codec: String, AtmosLoss)
    case downmixed(from: Int, to: Int)
    /// No engine is known to play this file; it's tried anyway.
    case mayNotPlay(reason: String)
    /// A picture step asked for in the settings isn't applied.
    case frameProcessingSkipped(FrameProcessing, ProcessingSkip)

    public enum ProcessingSkip: String, Sendable, Equatable, Codable {
        /// Only the native engine processes pictures.
        case engineCannotProcess
        /// Processing would lose the Dolby Vision metadata, and Dolby Vision is the better picture.
        case keepsDolbyVision
        /// The native engine in this build has no stage for it yet (`NativeFeature`).
        case notBuilt
    }

    public var message: String {
        switch self {
        case let .dolbyVisionNotShown(reason, showing):
            let why = switch reason {
            case .displayLacksDolbyVision: "the display doesn't support Dolby Vision"
            case .deviceLacksDolbyVision: "this device can't decode Dolby Vision"
            case .engineCannotOutputDolbyVision: "this file plays in MPV, which tone-maps Dolby Vision itself"
            case .userPrefersBaseLayer: "profile 7 is set to play its base layer"
            case .profileNotSupported: "this Dolby Vision profile plays as its base layer"
            case .profile7ConversionUnavailable: "profile 7 conversion isn't available yet"
            }
            return "Dolby Vision shown as \(showing.displayName): \(why)."
        case let .enhancementLayerDropped(full):
            return switch full {
            case true?: "Profile 7 converted to 8.1: the full enhancement layer is dropped (some detail is lost)."
            case false?: "Profile 7 converted to 8.1: the minimal enhancement layer is dropped (nothing is lost)."
            case nil: "Profile 7 converted to 8.1: the enhancement layer is dropped."
            }
        case let .toneMapped(from, to):
            return "\(from.displayName) tone-mapped to \(to.displayName) for this display."
        case .hdr10PlusShownAsHDR10:
            return "HDR10+ shown as HDR10: its dynamic metadata isn't used."
        case let .atmosNotPassedThrough(codec, reason):
            let why = switch reason {
            case .platformCannotPassthrough: "Apple devices can't bitstream \(Self.audioCodecName(codec))"
            case .engineCannotPassthrough: "this player engine decodes all audio"
            case .routeCannotPassthrough: "the current audio output takes PCM only"
            case .passthroughTurnedOff: "passthrough is turned off"
            }
            return "Atmos decoded to PCM, height channels lost: \(why)."
        case let .downmixed(from, to):
            return "\(from) channels mixed down to \(to) for this output."
        case let .mayNotPlay(reason):
            return "This file may not play: \(reason)."
        case let .frameProcessingSkipped(step, reason):
            let why = switch reason {
            case .engineCannotProcess: "this file plays in a player engine that can't process pictures"
            case .keepsDolbyVision: "it would lose Dolby Vision"
            case .notBuilt: "it isn't available in this version yet"
            }
            return "\(step.displayName) is off for this file: \(why)."
        }
    }

    static func audioCodecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "truehd", "mlp": "TrueHD"
        case "dca", "dts": "DTS"
        case "eac3": "Dolby Digital Plus"
        case "ac3": "Dolby Digital"
        case "aac": "AAC"
        case "flac": "FLAC"
        case "opus": "Opus"
        case "": "this audio"
        default: codec.uppercased()
        }
    }
}

public extension VideoSignal {
    var displayName: String {
        switch self {
        case .sdr: "SDR"
        case .hlg: "HLG"
        case .hdr10: "HDR10"
        case .hdr10Plus: "HDR10+"
        case .dolbyVision: "Dolby Vision"
        }
    }
}
