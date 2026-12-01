import AVFoundation
import CoreMedia
import Foundation

/// The clock the transport drives (`PlaybackCore`). A protocol so the core's rules are testable
/// with a fake clock, without renderers.
protocol TransportClock: AnyObject {
    /// The position on the clock now; may be non-finite before anything has played.
    var time: TimeInterval { get }
    var rate: Float { get set }
    /// Stops the clock at `time`.
    func hold(at time: TimeInterval)
    /// Starts the clock from `time` at `rate`.
    func run(at time: TimeInterval, rate: Float)
    /// Starts the clock from `time` at `rate` at exactly `hostTime` (host clock seconds).
    func run(at time: TimeInterval, rate: Float, atHostTime hostTime: TimeInterval)
}

/// The one clock the native engine's video and audio renderers follow
/// (`AVSampleBufferRenderSynchronizer`). The only code that touches the synchronizer: everything
/// else reads it through this, from any thread (`reader`).
final class PlaybackClock: TransportClock, @unchecked Sendable {   // The synchronizer is thread-safe.
    private let synchronizer = AVSampleBufferRenderSynchronizer()

    init(renderers: [any AVQueuedSampleBufferRendering]) {
        renderers.forEach(synchronizer.addRenderer)
    }

    var time: TimeInterval { synchronizer.currentTime().seconds }

    var rate: Float {
        get { synchronizer.rate }
        set { synchronizer.rate = newValue }
    }

    func hold(at time: TimeInterval) {
        synchronizer.setRate(0, time: CMTime(seconds: time, preferredTimescale: 90_000))
    }

    func run(at time: TimeInterval, rate: Float) {
        synchronizer.setRate(rate, time: CMTime(seconds: time, preferredTimescale: 90_000))
    }

    /// Starts the clock from `time` at `rate` at exactly `hostTime` (host clock seconds).
    func run(at time: TimeInterval, rate: Float, atHostTime hostTime: TimeInterval) {
        synchronizer.setRate(rate, time: CMTime(seconds: time, preferredTimescale: 90_000),
                             atHostTime: CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000))
    }

    /// The clock's position at `hostTime` (seconds on the host clock), nil before it has a time.
    func time(atHostTime hostTime: TimeInterval) -> TimeInterval? {
        let host = CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000)
        let time = CMSyncConvertTime(host, from: CMClockGetHostTimeClock(), to: synchronizer.timebase)
        return time.isNumeric ? time.seconds : nil
    }

    /// Calls `handler` on the main queue when the running clock reaches `time`. Pass the result to
    /// `removeObserver`.
    func observe(reaching time: TimeInterval, _ handler: @escaping @MainActor () -> Void) -> Any {
        synchronizer.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: time, preferredTimescale: 90_000))],
                                             queue: .main) {
            MainActor.assumeIsolated { handler() }
        }
    }

    func removeObserver(_ observer: Any) {
        synchronizer.removeTimeObserver(observer)
    }

    /// A read-only view for the feeds (late-frame checks, the decode lead).
    var reader: NativePipeline.Clock { NativePipeline.Clock(clock: self) }

    /// Calls `handler` on the main queue whenever the rate changes (the playback trace).
    func observeRateChanges(_ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: AVSampleBufferRenderSynchronizer.rateDidChangeNotification,
                                               object: synchronizer, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}
