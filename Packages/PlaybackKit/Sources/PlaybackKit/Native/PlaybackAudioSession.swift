import AVFoundation
import MediaCore
import os

/// The app's audio session for video playback (iOS and tvOS; macOS has none). Long-form video
/// routing, multichannel content allowed, and as many output channels as the route has, so decoded
/// 5.1/7.1 PCM reaches a receiver as such instead of being mixed down to stereo. Failures are logged:
/// playback still works, possibly in stereo.
enum PlaybackAudioSession {
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.AudioSession")

    @MainActor
    static func activate() {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        do {
            #if os(iOS)
            try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
            #else
            // tvOS has no route-sharing choice: it is a long-form video device already.
            try session.setCategory(.playback, mode: .moviePlayback)
            #endif
            try session.setActive(true)
            try session.setSupportsMultichannelContent(true)
            let channels = min(session.maximumOutputNumberOfChannels, 8)
            if channels > 1 { try session.setPreferredOutputNumberOfChannels(channels) }
        } catch {
            logger.error("Audio session setup failed: \(String(describing: error), privacy: .public)")
        }
        #endif
    }
}
