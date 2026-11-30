import Foundation

/// What the core seeks: the pipeline below it. A protocol so the transport rules are testable
/// without FFmpeg or renderers.
protocol SeekablePipeline: AnyObject {
    /// Clears what is queued and seeks; `PlaybackCore.prerolled(_:)` follows with the returned generation.
    func requestSeek(to time: TimeInterval) -> Int
    var buffer: BufferStatus { get }
}

/// A move of the playback position. Every one goes through `PlaybackCore.seek`, whoever asks.
struct SeekRequest: Equatable {
    enum Reason: String, Equatable {
        /// Through `PlayerAdapter.seek`: the user, or the session (auto-skip, skip buttons, handovers).
        case user
        /// The start position, while loading.
        case opening
        /// Re-sending the picture where it is (the layer moved to a window).
        case redisplay
        /// Play after the end: from the start.
        case restart
        /// Re-sending the sound where it is: the system flushed the audio renderer (the HDMI output
        /// changed, e.g. another player's Dolby bitstream ended).
        case outputChanged
        /// Re-sending the picture where it is after the video side was lost: the decoder session
        /// was invalidated, or the renderer failed or needs a flush (backgrounding, an HDMI mode
        /// switch).
        case recover
    }

    var target: TimeInterval
    var reason: Reason

    /// Moving away from the end makes an ended player paused again (not a redisplay or the opening seek).
    var leavesEnd: Bool { reason == .user || reason == .restart }
}

/// The native engine's brain: the transport state, the clock and the buffering rules. It decides
/// when the clock runs; the pipeline only fills buffers and the engine only translates
/// `PlayerAdapter` calls and reports. Main-actor bound like the engine.
///
/// - The state changes only here, and every change is sent to `onState`.
/// - `intent` is what the user asked for (play or pause); `state` is what is happening (a player
///   meant to play may be buffering, or loading).
/// - A seek waits until the frame at the target is with the renderer (`prerolled`). A newer seek
///   supersedes older ones still waiting: they return at once and leave the clock alone, so a run
///   of seeks (scrubbing) ends where the last one went.
@MainActor
final class PlaybackCore {
    enum Intent: Equatable { case pause, play }

    private(set) var state: PlayerState = .idle {
        didSet { if state != oldValue { onState(state) } }
    }
    private(set) var intent = Intent.pause
    /// The position, kept from the clock while playing (`tick`), exactly where it stopped when paused.
    private(set) var currentTime: TimeInterval = 0
    var duration: TimeInterval?
    let clock: any TransportClock
    var policy = BufferPolicy()

    /// The rate while playing: 1, or a catch-up rate during a quality handover.
    private(set) var playRate: Float = 1
    private var pipeline: (any SeekablePipeline)?
    private var prerollWaiters: [(generation: Int, once: ResumeOnce<Void>)] = []
    /// The newest seek's generation: an older seek that returns doesn't touch the clock.
    private var latestSeek: Int?

    private let onState: (PlayerState) -> Void
    private let log: (TimeInterval, String) -> Void

    /// - Parameters:
    ///   - onState: every state change, in order.
    ///   - log: trace lines (position, message).
    init(clock: any TransportClock, onState: @escaping (PlayerState) -> Void = { _ in },
         log: @escaping (TimeInterval, String) -> Void = { _, _ in }) {
        self.clock = clock
        self.onState = onState
        self.log = log
    }

    var isActive: Bool { pipeline != nil }

    /// The position right now, read from the clock rather than the last tick.
    var preciseTime: TimeInterval {
        let time = clock.time
        return pipeline != nil && time.isFinite ? max(0, time) : currentTime
    }

    // MARK: Lifecycle

    func beginLoading() {
        state = .loading
    }

    /// The pipeline the file is opening in: transport calls act on it from now on.
    func attach(_ pipeline: any SeekablePipeline) {
        self.pipeline = pipeline
    }

    /// The pipeline was stopped (a failed open): transport calls do nothing until the next one.
    func detach() {
        pipeline = nil
    }

    /// Opened and at the start position: ready to play.
    func loaded() {
        state = .paused
    }

    /// Back to idle: waiting seeks return, the clock stops at zero.
    func reset() {
        pipeline = nil
        prerollWaiters.forEach { $0.once.resume() }
        prerollWaiters = []
        latestSeek = nil
        intent = .pause
        clock.hold(at: 0)
        playRate = 1
        currentTime = 0
        duration = nil
        state = .idle
    }

    /// Waiting seeks return at once, so a `load` still waiting for its first frame throws now
    /// (and the session moves on to the next engine) instead of after the seek timeout.
    @discardableResult
    func fail(_ error: PlaybackError) -> PlaybackError {
        intent = .pause
        clock.rate = 0
        state = .failed(error)
        prerollWaiters.forEach { $0.once.resume() }
        prerollWaiters = []
        return error
    }

    var hasFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    // MARK: Transport

    /// Starts from where it is paused at exactly `hostTime`, if enough is buffered to start at once.
    func play(atHostTime hostTime: TimeInterval) -> Bool {
        guard let pipeline, !hasFailed, state == .paused, policy.canStart(from: currentTime, buffer: pipeline.buffer) else {
            return false
        }
        intent = .play
        clock.run(at: currentTime, rate: playRate, atHostTime: hostTime)
        state = .playing
        log(currentTime, "play at a host time")
        return true
    }

    /// Call only when not ended (the engine restarts from the beginning then).
    func play() {
        guard pipeline != nil, !hasFailed else { return }
        intent = .play
        clock.rate = playRate
        state = .playing
        log(currentTime, "play")
    }

    func pause() {
        guard pipeline != nil else { return }
        intent = .pause
        clock.rate = 0
        // Exactly where the clock stopped, not the last tick.
        let stopped = clock.time
        if stopped.isFinite { currentTime = max(0, stopped) }
        if state == .playing || state == .buffering { state = .paused }
        log(currentTime, "pause")
    }

    /// Moves the clock and the file to the target and waits (bounded) until the frame there is with
    /// the renderer; playing resumes if it was playing.
    func seek(_ request: SeekRequest) async {
        guard let pipeline else { return }
        let target = min(max(0, request.target), duration.map { max(0, $0 - 0.001) } ?? .greatestFiniteMagnitude)
        clock.hold(at: target)
        log(currentTime, String(format: "seek to %.3f", target) + (request.reason == .user ? "" : " (\(request.reason.rawValue))"))
        currentTime = target
        // Older seeks still waiting are superseded: they return now and leave the clock alone.
        prerollWaiters.forEach { $0.once.resume() }
        prerollWaiters = []
        let generation = pipeline.requestSeek(to: target)
        latestSeek = generation
        try? await ResumeOnce<Void>.wait(timeout: Timeouts.seek, timeoutError: .engine("seek timed out")) { once in
            prerollWaiters.append((generation, once))
        }
        guard self.pipeline === pipeline else { return }
        // A timed-out wait is still listed; its preroll will never matter now.
        prerollWaiters.removeAll { $0.generation == generation }
        guard !hasFailed else { return }
        if request.leavesEnd, state == .ended { state = .paused }
        guard latestSeek == generation else { return }
        if intent == .play {
            if policy.canStart(from: target, buffer: pipeline.buffer) {
                clock.run(at: target, rate: playRate)
                if state == .buffering { state = .playing }
            } else {
                // Playing resumes once enough is buffered (`advance`).
                state = .buffering
            }
        }
    }

    /// The pipeline handed the first frame of seek `generation` (or a later one) to its renderer.
    func prerolled(_ generation: Int) {
        let ready = prerollWaiters.filter { $0.generation <= generation }
        prerollWaiters.removeAll { $0.generation <= generation }
        ready.forEach { $0.once.resume() }
    }

    /// Plays at `rate` (close to 1) to catch up with another stream; 1 again afterwards. Going back to
    /// 1 works in any state, so a stream paused mid-catch-up doesn't resume at the catch-up rate.
    /// - Parameter allowed: false when the audio can't change rate (passthrough).
    func setCatchUpRate(_ rate: Double, allowed: Bool) -> Bool {
        guard pipeline != nil else { return false }
        if rate == 1 {
            playRate = 1
            if state == .playing { clock.rate = 1 }
            return true
        }
        guard state == .playing, allowed else { return false }
        playRate = Float(rate)
        clock.rate = playRate
        return true
    }

    // MARK: Ticks

    /// Takes the clock's position (every tick).
    func updateTime() {
        let time = clock.time
        if time.isFinite { currentTime = max(0, time) }
    }

    /// Applies the buffering rules while the user wants it playing.
    func advance(_ buffer: BufferStatus) {
        guard intent == .play else { return }
        switch policy.decide(state: state, time: currentTime, buffer: buffer, duration: duration) {
        case .none:
            break
        case let .end(at):
            intent = .pause
            clock.rate = 0
            currentTime = at
            state = .ended
        case .stall:
            clock.hold(at: currentTime)
            state = .buffering
            log(currentTime, String(format: "BUFFERING: ran dry (%.2f s demuxed ahead)", buffer.bufferedUntil - currentTime))
        case .resume:
            clock.run(at: currentTime, rate: playRate)
            state = .playing
            log(currentTime, "buffering over")
        }
    }
}
