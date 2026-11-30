import AVFoundation
import Foundation
import PlaybackKit
import VideoToolbox

/// The device as the planner needs it, measured at the start of each playback: the engines and
/// decoders, what the screen shows (on Apple TV, the TV's own HDR modes and Match Content), and
/// where the sound goes (`AudioRouteProbe`: an HDMI receiver's channels and Dolby passthrough).
enum CapabilityProbe {
    /// The slow queries (the TV's HDR modes ask the display over HDMI, which can take a good part of
    /// a second on Apple TV) run off the main thread, so the player's fade-in doesn't freeze.
    @MainActor
    static func environment() async -> PlaybackEnvironment {
        let platform = Platform.current
        async let route = AudioRouteProbe.current()
        let (signals, decodesAV1) = await Task.detached(priority: .userInitiated) {
            (signals(platform), VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
        }.value
        let device = DeviceCapabilities(platform: platform, engines: [.native, .avPlayer, .mpv],
                                        nativeFeatures: nativeFeatures(platform),
                                        decodesAV1: decodesAV1,
                                        decodesDolbyVision: decodesDolbyVision)
        #if os(tvOS)
        let matching = DisplayMatching.isEnabled
        let display = DisplayCapabilities(signals: signals, matchesDynamicRange: matching, matchesFrameRate: matching)
        #else
        let display = DisplayCapabilities(signals: signals)
        #endif
        let environment = PlaybackEnvironment(device: device, display: display, audio: await route)
        last = environment
        knownSignals = signals
        return environment
    }

    /// The system's Dolby Vision decoder runs on the hardware HEVC decoder: every Apple TV 4K and
    /// Apple silicon Mac has one; a Mac without it can't decode Dolby Vision (nor 4K HEVC smoothly),
    /// so plans then use the base layer or MPV. Fixed for the device, so asked once.
    static let decodesDolbyVision = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)

    /// The last measured environment, kept for `quickEnvironment`.
    @MainActor private static var last: PlaybackEnvironment?
    /// What the TV shows, from the launch warm-up or the last measure.
    @MainActor private static var knownSignals: Set<VideoSignal>?

    /// The environment without the slow queries (the TV's HDR modes over HDMI, the audio route),
    /// for the TV mode the moment a title is picked (`PlaybackSession.expectedDisplayMode`): the
    /// last measured one with Match Content read again, else the warm-up's display with a stereo
    /// route (the sound doesn't change the picture's mode). Nil before the warm-up has measured.
    @MainActor
    static func quickEnvironment() -> PlaybackEnvironment? {
        #if os(tvOS)
        let matching = DisplayMatching.isEnabled
        if var environment = last {
            environment.display = DisplayCapabilities(signals: environment.display.signals,
                                                      matchesDynamicRange: matching, matchesFrameRate: matching)
            return environment
        }
        guard let signals = knownSignals else { return nil }
        let platform = Platform.current
        let device = DeviceCapabilities(platform: platform, engines: [.native, .avPlayer, .mpv],
                                        nativeFeatures: nativeFeatures(platform), decodesAV1: false,
                                        decodesDolbyVision: decodesDolbyVision)
        return PlaybackEnvironment(device: device,
                                   display: DisplayCapabilities(signals: signals, matchesDynamicRange: matching,
                                                                matchesFrameRate: matching),
                                   audio: AudioRoute(maxPCMChannels: 2))
        #else
        return nil   // only the Apple TV changes the display's mode
        #endif
    }

    /// At launch, off the main thread: the media services and the display query start then, not on
    /// the first play.
    static func warmUp() async {
        async let services: Void = PlaybackWarmUp.run()
        let measured = await Task.detached(priority: .utility) { signals(.current) }.value
        await MainActor.run { if knownSignals == nil { knownSignals = measured } }
        await services
    }

    /// Everything built, on every platform: the shared player draws `PlayerModel.subtitlePictures`
    /// (PGS, VobSub, DVB and libass's ASS) on Apple TV and iPhone as on the Mac.
    static func nativeFeatures(_ platform: Platform) -> Set<NativeFeature> {
        NativeFeature.built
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
