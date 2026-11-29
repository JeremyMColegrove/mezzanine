import AVFoundation
import VideoToolbox

/// Starts the system's media services once at launch, off the main thread, so the first play
/// doesn't. The first sample-buffer renderer, render synchronizer and audio-session category in a
/// process each connect to the media server, which on Apple TV blocked the main thread long enough
/// to freeze the player's fade-in on the first play after launch.
public enum PlaybackWarmUp {
    public static func run() async {
        await Task.detached(priority: .utility) {
            #if os(iOS) || os(tvOS)
            // The category only: activating would take the audio route before anything plays.
            PlaybackAudioSession.setCategory()
            #endif
            let video = AVSampleBufferVideoRenderer()   // the display layer's renderer; the layer itself is main-actor
            let audio = AVSampleBufferAudioRenderer()
            let synchronizer = AVSampleBufferRenderSynchronizer()
            synchronizer.addRenderer(video)
            synchronizer.addRenderer(audio)
            _ = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
            synchronizer.removeRenderer(audio, at: .zero)
            synchronizer.removeRenderer(video, at: .zero)
        }.value
    }
}
