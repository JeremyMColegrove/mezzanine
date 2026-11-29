import AVFoundation
import Foundation
import PlaybackKit
import VideoToolbox

/// The device as the planner needs it, measured at the start of each playback. A first version:
/// the tvOS details (Dolby Vision TV, Match Content, HDMI channels and passthrough) come with M6.
enum CapabilityProbe {
    /// The slow queries (the TV's HDR modes ask the display over HDMI, which can take a good part of
    /// a second on Apple TV) run off the main thread, so the player's fade-in doesn't freeze.
    @MainActor
    static func environment() async -> PlaybackEnvironment {
        let platform = Platform.current
        let (signals, decodesAV1) = await Task.detached(priority: .userInitiated) {
            (signals(platform), VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
        }.value
        let device = DeviceCapabilities(platform: platform, engines: [.native, .avPlayer, .mpv],
                                        nativeFeatures: nativeFeatures(platform),
                                        decodesAV1: decodesAV1,
                                        decodesDolbyVision: true)
        #if os(tvOS)
        let matching = DisplayMatching.isEnabled
        let display = DisplayCapabilities(signals: signals, matchesDynamicRange: matching, matchesFrameRate: matching)
        #else
        let display = DisplayCapabilities(signals: signals)
        #endif
        return PlaybackEnvironment(device: device, display: display, audio: AudioRoute(maxPCMChannels: 2))
    }

    /// At launch, off the main thread: the media services and the display query start then, not on
    /// the first play.
    static func warmUp() async {
        async let services: Void = PlaybackWarmUp.run()
        _ = await Task.detached(priority: .utility) { signals(.current) }.value
        await services
    }

    /// Bitmap subtitles and styled ASS (libass draws pictures too) need the app to draw
    /// `PlayerModel.subtitlePictures`; only the Mac app does so far (the tvOS player comes with M6),
    /// so elsewhere PGS/VobSub/ASS stay with MPV.
    static func nativeFeatures(_ platform: Platform) -> Set<NativeFeature> {
        platform == .macOS ? NativeFeature.built : NativeFeature.built.subtracting([.bitmapSubtitles, .styledASS])
    }

    nonisolated static func signals(_ platform: Platform) -> Set<VideoSignal> {
        var signals: Set<VideoSignal> = [.sdr]
        #if os(tvOS)
        // What the attached TV takes, not just what the Apple TV can output.
        let modes = AVPlayer.availableHDRModes
        if modes.contains(.hlg) { signals.insert(.hlg) }
        if modes.contains(.hdr10) { signals.insert(.hdr10) }
        if modes.contains(.dolbyVision) { signals.insert(.dolbyVision) }
        #else
        // The system's HDR path (EDR on a Mac) shows HDR10, HLG and Dolby Vision, mapped to the panel.
        if AVPlayer.eligibleForHDRPlayback {
            signals.formUnion([.hlg, .hdr10, .dolbyVision])
            if platform == .macOS { signals.insert(.hdr10Plus) }
        }
        #endif
        return signals
    }
}
