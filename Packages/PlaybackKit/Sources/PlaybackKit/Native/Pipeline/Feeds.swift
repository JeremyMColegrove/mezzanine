import AVFoundation
import CoreMedia
import Foundation
import MediaCore
import os

/// How the parts below the main actor tell the engine what happened.
struct PipelineEvents: Sendable {
    let queues: SampleQueues
    let send: @Sendable (NativePipeline.Event) -> Void
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "PlaybackKit.Native")

    /// Playback can't go on: kept for `status()` and sent as `.failed`.
    func failed(_ error: PlaybackError) {
        Self.logger.error("Native playback failed: \(String(describing: error), privacy: .public)")
        queues.locked { $0.failure = error }
        send(.failed(error))
    }
}

/// Feeds the video renderer on its own serial queue: compressed samples from the queue are decoded
/// with VideoToolbox (`VideoDecoder`), run through the picture steps (`FrameChain`), and the
/// finished frames handed over in presentation order (`RendererSink`), up to
/// `NativePipeline.decodedLead` ahead of the clock. Everything here but `kick`, `flush` and
/// `stop` runs on `queue`.
final class VideoFeed: @unchecked Sendable {   // Mutable state is confined to `queue`.
    let renderer: AVSampleBufferVideoRenderer
    /// Below the main thread's priority (`userInteractive`): the feeds work ahead of the clock, so
    /// they can wait a moment, and on Apple TV they must never take the CPU from focus moves and
    /// menu animations. Same for the audio feed and libass.
    private let queue = DispatchQueue(label: "app.mezzanine.native.video-feed", qos: .userInitiated)
    private let queues: SampleQueues
    private let events: PipelineEvents
    private let clock: NativePipeline.Clock?
    private let decoder = VideoDecoder()
    /// The picture steps after decoding (`VideoPlan.processing`); empty for most files.
    private let chain: FrameChain
    private let sink = RendererSink()
    /// Finished pictures in presentation order, not yet with the renderer.
    private var decodedFrames: [(frame: VideoFrame, generation: Int)] = []
    /// The decoder's held frames were drained at the end of the file, for this generation.
    private var drainedGeneration: Int?
    private var leadRetryScheduled = false
    /// Starts of the frames handed to the renderer that the clock hasn't reached yet (`FrameLead`).
    private var lead = FrameLead()
    private var reportedDecodeFailures = 0
    private var reportedMisordered = 0

    init(renderer: AVSampleBufferVideoRenderer, queues: SampleQueues, events: PipelineEvents, clock: NativePipeline.Clock?,
         chain: FrameChain = FrameChain()) {
        self.renderer = renderer
        self.chain = chain
        self.queues = queues
        self.events = events
        self.clock = clock
    }

    func start() {
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
    }

    /// New samples were queued: run the feed (the renderer may not ask while it's still ready for more).
    func kick() {
        queue.async { [weak self] in self?.feed() }
    }

    /// Once the video format is known, before the first picture: what the stages give out.
    func configure(input: FrameFormat) -> FrameFormat {
        queue.sync { chain.configure(input: input) }
    }

    /// The stages running and left out, with their cost (the stats overlay).
    var processingReport: FrameChain.Report {
        queue.sync { chain.report }
    }

    /// A seek: on the feed queue, so a sample being enqueued right now is flushed too.
    func flush() {
        queue.sync {
            renderer.flush()
            decoder.flush()
            chain.flush()
            decodedFrames.removeAll()
            lead.removeAll()
            drainedGeneration = nil
        }
    }

    func stop() {
        queue.sync {
            renderer.stopRequestingMediaData()
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
            decoder.invalidate()
            decodedFrames.removeAll()
            lead.removeAll()
        }
    }

    private func feed() {
        while renderer.isReadyForMoreMediaData {
            if let next = decodedFrames.first {
                let current = queues.locked { $0.generation }
                guard next.generation == current else {
                    decodedFrames.removeFirst()
                    continue
                }
                if !lead.mayEnqueue(next.frame.start, now: clock?.now.time) {
                    retryAfterLead()
                    return
                }
                decodedFrames.removeFirst()
                guard let buffer = sink.sampleBuffer(next.frame) else { continue }
                let prerolled = queues.locked { $0.claimPreroll(current) }
                renderer.enqueue(buffer)
                lead.enqueued(next.frame.start)
                noteEnqueued(start: next.frame.start)
                if prerolled { events.send(.prerolled(generation: current)) }
                continue
            }

            switch queues.take({ $0.takeVideo(drained: drainedGeneration) }) {
            case .idle:
                return
            case let .drain(generation):
                // End of the file: the frames the decoder still holds for reordering.
                drainedGeneration = generation
                let held = decoder.drain().flatMap(chain.process) + chain.drain()
                decodedFrames += held.map { ($0, generation) }
            case let .item(item, generation):
                guard item.generation == generation else { continue }
                do {
                    let pictures = try decoder.decode(item.buffer, show: !item.hidden)
                    decodedFrames += (chain.isEmpty ? pictures : pictures.flatMap(chain.process)).map { ($0, generation) }
                } catch {
                    events.failed(.engine(String(describing: error)))
                    return
                }
                if decoder.failedFrames != reportedDecodeFailures || decoder.misorderedFrames != reportedMisordered {
                    reportedDecodeFailures = decoder.failedFrames
                    reportedMisordered = decoder.misorderedFrames
                    let failures = reportedDecodeFailures, misordered = reportedMisordered
                    queues.locked {
                        $0.trace.videoDecodeFailures = failures
                        $0.trace.videoMisordered = misordered
                    }
                }
                if decoder.takeResyncRequest() {
                    // The session was lost or rebuilt mid-stream: re-seek here rather than freeze
                    // until the next keyframe.
                    events.send(.videoLost)
                    return
                }
            }
        }
    }

    /// The next frame is further ahead than `decodedLead`: try again shortly (the renderer may not
    /// ask again while it is still ready for more).
    private func retryAfterLead() {
        guard !leadRetryScheduled else { return }
        leadRetryScheduled = true
        queue.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            leadRetryScheduled = false
            feed()
        }
    }

    /// Counts a shown frame for the trace, and whether it reached the renderer too late to be shown on time.
    private func noteEnqueued(start: TimeInterval) {
        let lateness = clock.map { clock -> TimeInterval in
            let now = clock.now
            return now.rate > 0 ? now.time - start : 0
        } ?? 0
        queues.locked { $0.noteEnqueued(lateness: lateness) }
    }
}

/// How far ahead of the clock decoded frames may go to the renderer: `NativePipeline.decodedLead`
/// of time *and* at most `NativePipeline.maxFramesAhead` frames. Decoded 4K is ~25 MB a frame, so a
/// time window alone grows with the frame rate (0.5 s at 4K60 is ~750 MB); the count bounds it,
/// and still applies before the clock has a valid time.
struct FrameLead {
    private var starts: [TimeInterval] = []

    /// Whether a frame starting at `start` may go to the renderer now. `now`: the clock's time (nil
    /// or not finite: unknown).
    mutating func mayEnqueue(_ start: TimeInterval, now: TimeInterval?, lead: TimeInterval = NativePipeline.decodedLead,
                             maxFrames: Int = NativePipeline.maxFramesAhead) -> Bool {
        if let now, now.isFinite {
            starts.removeAll { $0 <= now }
            if start > now + lead { return false }
        }
        return starts.count < maxFrames
    }

    mutating func enqueued(_ start: TimeInterval) {
        starts.append(start)
    }

    mutating func removeAll() {
        starts.removeAll()
    }

    var count: Int { starts.count }
}

/// Feeds the audio renderer on its own serial queue from the audio queue (already decoded to PCM,
/// or compressed for the system).
final class AudioFeed: @unchecked Sendable {   // The renderer is only fed on `queue`.
    let renderer: AVSampleBufferAudioRenderer
    private let queue = DispatchQueue(label: "app.mezzanine.native.audio-feed", qos: .userInitiated)
    private let queues: SampleQueues
    private let events: PipelineEvents

    init(renderer: AVSampleBufferAudioRenderer, queues: SampleQueues, events: PipelineEvents) {
        self.renderer = renderer
        self.queues = queues
        self.events = events
    }

    func start() {
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
    }

    func kick() {
        queue.async { [weak self] in self?.feed() }
    }

    func flush() {
        queue.sync { renderer.flush() }
    }

    func stop() {
        queue.sync {
            renderer.stopRequestingMediaData()
            renderer.flush()
        }
    }

    private func feed() {
        while renderer.isReadyForMoreMediaData {
            guard case let .item(item, valid, prerolled) = queues.take({ $0.takeAudio() }) else { return }
            guard valid else { continue }
            renderer.enqueue(item.buffer)
            if let prerolled { events.send(.prerolled(generation: prerolled)) }
        }
    }
}
