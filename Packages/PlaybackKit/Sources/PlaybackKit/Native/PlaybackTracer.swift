import AVFoundation
import Foundation

/// Debug diagnostics for the native engine: what playback did, second by second (`lines`, shown as
/// `engineLog`). It only watches: nothing here changes playback.
@MainActor
final class PlaybackTracer {
    private var trace = PlaybackTrace()
    private let time: @MainActor () -> TimeInterval
    private var lastTick: ContinuousClock.Instant?
    private var lastLine: (at: ContinuousClock.Instant, counters: NativePipeline.TraceCounters)?
    /// The clock at the previous tick while playing, to spot it stalling or jumping against the wall clock.
    private var lastClockSample: (at: ContinuousClock.Instant, time: TimeInterval)?
    /// Over the current trace second: the clock's worst lag and lead against the wall clock between ticks.
    private var clockWorst: (behind: TimeInterval, ahead: TimeInterval) = (0, 0)
    /// The renderer's own counters at the previous trace line (frames shown, dropped, delayed).
    private var lastRendererMetrics: (total: Int, dropped: Int, corrupted: Int, optimized: Int, delay: TimeInterval)?
    /// Bumped by `reset`: renderer metrics asked for before it are dropped.
    private var epoch = 0
    private var observers: [NSObjectProtocol] = []

    /// - Parameter time: the playback position now, for each line.
    init(time: @escaping @MainActor () -> TimeInterval) {
        self.time = time
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    var lines: [String] { trace.lines }

    func log(_ message: String) { trace.log(at: time(), message) }
    func log(at position: TimeInterval, _ message: String) { trace.log(at: position, message) }

    /// A new file: an empty trace.
    func reset() {
        epoch += 1
        trace.removeAll()
        lastLine = nil
        lastClockSample = nil
        lastRendererMetrics = nil
    }

    /// Logs what the system does to the renderers and the clock behind the engine's back.
    func observe(audio: AVSampleBufferAudioRenderer, video: AVSampleBufferVideoRenderer, clock: PlaybackClock) {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ object: AnyObject, _ message: String) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.log(message) }
            })
        }
        observe(.AVSampleBufferAudioRendererWasFlushedAutomatically, audio,
                "AUDIO RENDERER FLUSHED by the system (output changed or interrupted)")
        observe(.AVSampleBufferAudioRendererOutputConfigurationDidChange, audio, "audio output configuration changed")
        observe(AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification, video,
                "video renderer's needs-a-flush-to-resume-decoding changed")
        observers.append(clock.observeRateChanges { [weak self] in self?.log("clock rate changed") })
    }

    func opened(_ info: NativePipeline.OpenInfo, audioCodec: String?, compressed: Bool) {
        let size = info.videoFormat.map { box -> String in
            let dimensions = CMVideoFormatDescriptionGetDimensions(box.description)
            return "\(dimensions.width)×\(dimensions.height)"
        } ?? "no video"
        let rate = info.frameRate.map { String(format: "%.3f fps", $0) } ?? "frame rate unknown"
        log("opened: \(info.videoCodec ?? "?") \(size) \(rate), Dolby Vision \(info.isDolbyVision)"
            + ", audio \(audioCodec ?? "none")\(compressed ? " (compressed)" : "")")
    }

    /// Every tick: a main thread that stalled between ticks shows as stutter in the app's own updates.
    func ticked(at now: ContinuousClock.Instant) {
        if let lastTick, now - lastTick > .milliseconds(150) {
            log("main thread stalled: \(Self.milliseconds(now - lastTick)) ms between ticks (normally 50)")
        }
        lastTick = now
    }

    /// Each tick: how far the clock moved against the wall clock. A stall or jump of the clock (the
    /// audio output's clock drives it) shows as stutter with every frame on time.
    /// - Parameter running: playing at rate 1 (otherwise the clock isn't expected to follow the wall).
    func sampleClock(_ clockTime: TimeInterval, at now: ContinuousClock.Instant, running: Bool) {
        guard running, clockTime.isFinite else {
            lastClockSample = nil
            return
        }
        defer { lastClockSample = (now, clockTime) }
        guard let last = lastClockSample else { return }
        let wall = (now - last.at) / .seconds(1)
        let deviation = (clockTime - last.time) - wall
        if deviation < 0 { clockWorst.behind = max(clockWorst.behind, -deviation) } else { clockWorst.ahead = max(clockWorst.ahead, deviation) }
        if abs(deviation) > 0.03 {
            trace.log(at: clockTime, String(format: "CLOCK %@ %.0f ms in %.0f ms of wall time", deviation < 0 ? "STALLED" : "JUMPED",
                                            abs(deviation) * 1000, wall * 1000))
        }
    }

    /// Once a second while playing or buffering: the buffer, frames handed over late, and the network.
    func second(_ counters: NativePipeline.TraceCounters, at now: ContinuousClock.Instant, state: PlayerState,
                renderer: AVSampleBufferVideoRenderer) {
        guard state == .playing || state == .buffering else {
            lastLine = nil
            return
        }
        guard let last = lastLine else {
            lastLine = (now, counters)
            return
        }
        let elapsed = (now - last.at) / .seconds(1)
        guard elapsed >= 1 else { return }
        lastLine = (now, counters)
        let frames = counters.videoEnqueued - last.counters.videoEnqueued
        let late = counters.videoLate - last.counters.videoLate
        let failures = counters.videoDecodeFailures - last.counters.videoDecodeFailures
        let misordered = counters.videoMisordered - last.counters.videoMisordered
        let megabits = Double(counters.bytesRead - last.counters.bytesRead) * 8 / elapsed / 1_000_000
        let clock = String(format: "clock vs wall -%.0f/+%.0f ms", clockWorst.behind * 1000, clockWorst.ahead * 1000)
        clockWorst = (0, 0)
        log(String(format: "%@ | queued video %.1f s, audio %.1f s | %d frames to renderer in %.2f s, %d late%@ | %@ | read %.1f Mbps",
                   state == .playing ? "playing" : "buffering", counters.videoQueued, counters.audioQueued,
                   frames, elapsed, late,
                   (late > 0 ? String(format: " (worst so far %.0f ms)", counters.worstLateness * 1000) : "")
                       + (failures > 0 ? ", \(failures) DECODE FAILURES" : "")
                       + (misordered > 0 ? ", \(misordered) OUT OF ORDER (dropped)" : ""),
                   clock, megabits))
        rendererMetrics(renderer)
    }

    /// What the video renderer itself did since the last line: frames it showed, dropped (decoded too
    /// late to show) or found corrupt, and how late it showed them in total. Logged as its own line.
    private func rendererMetrics(_ renderer: AVSampleBufferVideoRenderer) {
        let epoch = epoch
        renderer.loadVideoPerformanceMetrics { [weak self] metrics in
            guard let metrics else { return }
            let now = (total: metrics.totalNumberOfFrames, dropped: metrics.numberOfDroppedFrames,
                       corrupted: metrics.numberOfCorruptedFrames,
                       optimized: metrics.numberOfFramesDisplayedUsingOptimizedCompositing, delay: metrics.totalAccumulatedFrameDelay)
            Task { @MainActor in
                guard let self, self.epoch == epoch else { return }
                defer { self.lastRendererMetrics = now }
                guard let last = self.lastRendererMetrics else { return }
                let dropped = now.dropped - last.dropped
                let corrupted = now.corrupted - last.corrupted
                let flag = dropped > 0 || corrupted > 0 ? "RENDERER DROPPED" : "renderer"
                self.log(String(format: "%@: %d frames, %d dropped, %d corrupt, %d direct to display, frame delay %.0f ms",
                                flag, now.total - last.total, dropped, corrupted, now.optimized - last.optimized,
                                (now.delay - last.delay) * 1000))
            }
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }
}
