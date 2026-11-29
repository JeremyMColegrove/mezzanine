import CoreMedia
import Foundation

/// A sample buffer waiting in one of the pipeline's queues.
struct PipelineItem {
    let buffer: CMSampleBuffer
    let start: TimeInterval
    let end: TimeInterval
    let bytes: Int
    /// Video only: decoded as a reference for later frames, never shown (before a seek target).
    let hidden: Bool
    let generation: Int
    /// Audio only: the audio generation (track switches and delay changes restart the audio alone).
    var audioGeneration = 0
}

/// Everything the demux thread and the two feed queues share, guarded by `SampleQueues`' lock.
/// A plain value: the rules (when the queues are full, whether audio still counts for buffering,
/// what a seek resets) are testable without threads or renderers.
struct PipelineState {
    /// Bumped by every seek (and by stopping): anything produced for an older one is dropped.
    var generation = 0
    var pendingSeek: TimeInterval?
    /// The demux thread took `pendingSeek` and is seeking (a blocking network call).
    var seeking = false
    var stopRequested = false
    var videoQueue: [PipelineItem] = []
    var audioQueue: [PipelineItem] = []
    var queuedBytes = 0
    var videoQueued: TimeInterval = 0
    var audioQueued: TimeInterval = 0
    var videoDemuxedUntil: TimeInterval = 0
    var audioDemuxedUntil: TimeInterval = 0
    var endOfFile = false
    var failure: PlaybackError?
    var activeAudio: Int32?
    var audioDelay: TimeInterval = 0
    var displayFrom: TimeInterval?
    /// Audio starts here (the seek target, or a track switch's resync point).
    var audioFrom: TimeInterval?
    var audioGeneration = 0
    /// An audio-only restart at this time: the demux thread re-reads from there for the new audio.
    var pendingAudioResync: TimeInterval?
    /// Until the restarted audio arrives, buffering is judged by video alone.
    var audioResyncing = false
    /// While re-reading for an audio restart, video packets up to here (decode time) are queued already.
    var videoSkipThrough: TimeInterval?
    var lastVideoDecodeTime: TimeInterval = -.greatestFiniteMagnitude
    /// The seek whose first frame hasn't reached its renderer yet.
    var prerollGeneration: Int?
    var videoKickPending = false
    var audioKickPending = false
    var hasVideo = false
    var failedRPUs = 0
    var loggedRPUFailure = false
    var trace = NativePipeline.TraceCounters()
    /// Audio streams that can't be played (no decoder): they never produce samples.
    var unplayableAudio: Set<Int32> = []
    /// The file's average bitrate, for turning cached bytes into seconds.
    var fileBitRate: Int64?

    // MARK: Control

    /// Clears what is queued and asks the demux thread to seek. Returns the seek's generation.
    mutating func beginSeek(to time: TimeInterval) -> Int {
        generation += 1
        pendingSeek = max(0, time)
        pendingAudioResync = nil
        audioResyncing = false
        videoSkipThrough = nil
        clearQueues()
        videoDemuxedUntil = time
        audioDemuxedUntil = time
        endOfFile = false
        prerollGeneration = generation
        return generation
    }

    /// The demux thread landed `target` for `seekGeneration`: reading starts from there.
    mutating func finishSeek(to target: TimeInterval, generation seekGeneration: Int) {
        seeking = false
        guard generation == seekGeneration else { return }
        displayFrom = target
        audioFrom = target
        lastVideoDecodeTime = -.greatestFiniteMagnitude
    }

    /// Restarts the audio alone at `time` with `index` (nil: no audio) and `delay`.
    mutating func restartAudio(_ index: Int32?, delay: TimeInterval, at time: TimeInterval) {
        activeAudio = index
        audioDelay = delay
        audioGeneration += 1
        for item in audioQueue { queuedBytes -= item.bytes }
        audioQueue.removeAll()
        audioQueued = 0
        audioResyncing = index != nil
        // During a seek, the seek's own read starts the new audio at its target; a resync now would
        // skip video by the decode time from before the seek.
        if pendingSeek == nil, !seeking {
            audioDemuxedUntil = time
            pendingAudioResync = max(0, time)
            videoSkipThrough = lastVideoDecodeTime
            endOfFile = false
        }
    }

    mutating func requestStop() {
        stopRequested = true
        generation += 1
        clearQueues()
    }

    mutating func clearQueues() {
        videoQueue.removeAll()
        audioQueue.removeAll()
        queuedBytes = 0
        videoQueued = 0
        audioQueued = 0
    }

    // MARK: Demux thread

    /// What the demux thread does next.
    enum Work: Equatable {
        case stop
        case seek(TimeInterval, generation: Int)
        case resyncAudio(TimeInterval, generation: Int)
        case read(ReadContext)
    }

    /// A snapshot for one packet read: packets for an older generation are dropped when queued.
    struct ReadContext: Equatable {
        let generation: Int
        let audioGeneration: Int
        let audioIndex: Int32?
        let audioDelay: TimeInterval
        let displayFrom: TimeInterval?
        let audioFrom: TimeInterval?
        let skipVideoThrough: TimeInterval?
    }

    /// Whether the demux thread has nothing to do and waits.
    var demuxIsIdle: Bool {
        !stopRequested && pendingSeek == nil && pendingAudioResync == nil && (endOfFile || queuesFull)
    }

    /// Takes the next piece of work. Call only when `demuxIsIdle` is false.
    mutating func takeWork() -> Work {
        if stopRequested { return .stop }
        if let target = pendingSeek {
            pendingSeek = nil
            seeking = true
            return .seek(target, generation: generation)
        }
        if let resync = pendingAudioResync {
            pendingAudioResync = nil
            return .resyncAudio(resync, generation: generation)
        }
        return .read(ReadContext(generation: generation, audioGeneration: audioGeneration, audioIndex: activeAudio,
                                 audioDelay: audioDelay, displayFrom: displayFrom, audioFrom: audioFrom,
                                 skipVideoThrough: videoSkipThrough))
    }

    /// Whether what was read for `context` still counts (no seek or audio restart came meanwhile).
    func accepts(_ context: ReadContext) -> Bool {
        context.generation == generation && pendingSeek == nil && pendingAudioResync == nil
    }

    mutating func append(video item: PipelineItem, decodeTime: TimeInterval) {
        videoSkipThrough = nil
        videoQueue.append(item)
        queuedBytes += item.bytes
        videoQueued += item.end - item.start
        videoDemuxedUntil = max(videoDemuxedUntil, item.end)
        lastVideoDecodeTime = max(lastVideoDecodeTime, decodeTime)
    }

    mutating func append(audio items: [PipelineItem]) {
        for item in items {
            audioQueue.append(item)
            queuedBytes += item.bytes
            audioQueued += item.end - item.start
            audioDemuxedUntil = max(audioDemuxedUntil, item.end)
        }
    }

    /// The end of the file was read for `context`. Returns the generation whose preroll this ends
    /// (a seek past the last frame: nothing more will arrive), if any.
    mutating func reachedEnd(_ context: ReadContext, drainedAudio: [PipelineItem]) -> Int? {
        if context.audioGeneration == audioGeneration { append(audio: drainedAudio) }
        videoSkipThrough = nil
        endOfFile = true
        guard prerollGeneration == generation else { return nil }
        prerollGeneration = nil
        return generation
    }

    /// Full when every active queue holds its target, or memory is at the cap.
    var queuesFull: Bool {
        if queuedBytes >= NativePipeline.maxQueuedBytes { return true }
        let videoFull = !hasVideo || videoQueued >= NativePipeline.queueTarget
        let audioFull = !audioIsExpected || audioQueued >= NativePipeline.queueTarget
        return videoFull && audioFull
    }

    /// Whether the active audio is still arriving, so buffering waits for it. Not when it can't be
    /// played, nor when it has fallen far behind the video (a track that ended early, or a long gap
    /// in it): waiting for it would stall playback for good, since the video queue fills up and the
    /// paused renderers drain nothing.
    var audioIsExpected: Bool {
        guard let activeAudio, !unplayableAudio.contains(activeAudio) else { return false }
        if audioResyncing || !hasVideo { return true }
        return videoDemuxedUntil - audioDemuxedUntil <= NativePipeline.queueTarget && queuedBytes < NativePipeline.maxQueuedBytes
    }

    // MARK: Feeds

    /// Marks a feed as asked to run; false when it already is (one kick at a time).
    mutating func claimKick(video: Bool) -> Bool {
        if video {
            defer { videoKickPending = true }
            return !videoKickPending
        }
        defer { audioKickPending = true }
        return !audioKickPending
    }

    enum VideoTake {
        case item(PipelineItem, generation: Int)
        /// The queue is empty at the end of the file: release the frames the decoder holds.
        case drain(generation: Int)
        case idle
    }

    /// The next compressed video sample. `drained`: the generation the feed already drained.
    mutating func takeVideo(drained: Int?) -> VideoTake {
        guard !videoQueue.isEmpty else {
            if endOfFile, drained != generation { return .drain(generation: generation) }
            videoKickPending = false
            return .idle
        }
        let item = videoQueue.removeFirst()
        queuedBytes -= item.bytes
        videoQueued -= item.end - item.start
        return .item(item, generation: generation)
    }

    enum AudioTake {
        /// `prerolled`: this is the first audio after the seek target with no video (the preroll).
        case item(PipelineItem, valid: Bool, prerolled: Int?)
        case idle
    }

    mutating func takeAudio() -> AudioTake {
        guard !audioQueue.isEmpty else {
            audioKickPending = false
            return .idle
        }
        let item = audioQueue.removeFirst()
        queuedBytes -= item.bytes
        audioQueued -= item.end - item.start
        let valid = item.generation == generation && item.audioGeneration == audioGeneration
        let prerolled = !hasVideo && valid && prerollGeneration == generation
        if prerolled { prerollGeneration = nil }
        return .item(item, valid: valid, prerolled: prerolled ? generation : nil)
    }

    /// The first frame of `current`'s seek is going to the renderer: true once.
    mutating func claimPreroll(_ current: Int) -> Bool {
        guard prerollGeneration == current else { return false }
        prerollGeneration = nil
        return true
    }

    /// Counts a shown frame for the trace, and whether it reached the renderer late.
    mutating func noteEnqueued(lateness: TimeInterval) {
        trace.videoEnqueued += 1
        if lateness > 0 {
            trace.videoLate += 1
            trace.worstLateness = max(trace.worstLateness, lateness)
        }
    }

    // MARK: Reading

    func status() -> NativePipeline.Status {
        let audioCounts = audioIsExpected && !audioResyncing
        let active: [TimeInterval] = (hasVideo ? [videoDemuxedUntil] : []) + (audioCounts ? [audioDemuxedUntil] : [])
        var trace = trace
        trace.videoQueued = videoQueued
        trace.audioQueued = audioQueued
        return NativePipeline.Status(bufferedUntil: active.min() ?? videoDemuxedUntil, endOfFile: endOfFile,
                                     endTime: active.max() ?? 0, failure: failure, failedRPUs: failedRPUs, trace: trace)
    }
}

/// The lock around `PipelineState`. The demux thread waits on it while the queues are full; taking
/// samples out signals it, seeks and stops wake it.
final class SampleQueues: @unchecked Sendable {   // `state` is only touched with `condition` held.
    private let condition = NSCondition()
    private var state = PipelineState()

    func locked<T>(_ body: (inout PipelineState) throws -> T) rethrows -> T {
        condition.lock()
        defer { condition.unlock() }
        return try body(&state)
    }

    /// Changes the state and wakes the demux thread (a seek, an audio restart, a stop).
    func control<T>(_ body: (inout PipelineState) -> T) -> T {
        condition.lock()
        defer {
            condition.broadcast()
            condition.unlock()
        }
        return body(&state)
    }

    /// Takes samples out (room in the queues): wakes the demux thread if it waits for room.
    func take<T>(_ body: (inout PipelineState) -> T) -> T {
        condition.lock()
        defer {
            condition.signal()
            condition.unlock()
        }
        return body(&state)
    }

    /// Demux thread: waits until there is something to do, then takes it.
    func nextWork() -> PipelineState.Work {
        condition.lock()
        defer { condition.unlock() }
        while state.demuxIsIdle {
            condition.wait(until: Date().addingTimeInterval(0.25))
        }
        return state.takeWork()
    }
}
