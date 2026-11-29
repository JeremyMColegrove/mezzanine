import AVFoundation
import MediaCore
import os
import PlaybackPlanner

/// Where the sound goes, as the planner needs it (`AudioRoute`), measured when playback starts.
///
/// - **Apple TV / iPhone:** the audio session's channel count for the current route (an HDMI
///   receiver or TV reports its own: 6 for 5.1, 8 for 7.1). Over HDMI, Dolby Digital and Dolby
///   Digital Plus count as passthrough: tvOS bitstreams them when the TV or receiver takes them and
///   decodes them itself otherwise, and no API says which before something plays
///   (`AVAudioSession.renderingMode` is resolved per playing item; it is shown in the stats).
///   AirPods and other spatial headphones render Atmos themselves.
/// - **Mac:** stereo, no passthrough (the system decodes Dolby to the output).
public enum AudioRouteProbe {
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.AudioRoute")

    /// Activates the session first (iOS/tvOS), so the channel count is the route's, not the
    /// stereo default an inactive session reports. Off the main thread: activation waits on HDMI.
    public static func current() async -> AudioRoute {
        #if os(iOS) || os(tvOS)
        await PlaybackAudioSession.activate()
        return await Task.detached(priority: .userInitiated) { () -> AudioRoute in
            let session = AVAudioSession.sharedInstance()
            let outputs = session.currentRoute.outputs
            let route = route(channels: session.maximumOutputNumberOfChannels,
                              ports: outputs.map(\.portType),
                              spatial: outputs.contains { $0.isSpatialAudioEnabled })
            logger.info("Audio route: \(outputs.map(\.portType.rawValue).joined(separator: ", "), privacy: .public), \(route.maxPCMChannels) channels, passthrough \(route.passthrough.map(\.rawValue).sorted().joined(separator: "/"), privacy: .public)")
            return route
        }.value
        #else
        return AudioRoute(maxPCMChannels: 2)
        #endif
    }

    #if os(iOS) || os(tvOS)
    /// Pure, for tests: what the route's facts mean for the planner.
    static func route(channels: Int, ports: [AVAudioSession.Port], spatial: Bool) -> AudioRoute {
        let hdmi = ports.contains(.HDMI)
        return AudioRoute(maxPCMChannels: min(max(channels, 1), 8),
                          passthrough: hdmi ? [.ac3, .eac3] : [],
                          rendersSpatialAudio: spatial && !hdmi)
    }

    /// The system's resolved output for what is playing now ("Dolby Atmos", "Surround"…), for the
    /// stats overlay. Nil before anything plays.
    public static var renderingModeName: String? {
        switch AVAudioSession.sharedInstance().renderingMode {
        case .notApplicable: nil
        case .monoStereo: "Stereo"
        case .surround: "Multichannel PCM"
        case .spatialAudio: "Spatial Audio"
        case .dolbyAudio: "Dolby Audio"
        case .dolbyAtmos: "Dolby Atmos"
        @unknown default: nil
        }
    }
    #else
    public static var renderingModeName: String? { nil }
    #endif
}
