import AVFoundation
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import MediaCore
import os

/// The native engine below the main actor: a demux thread that owns FFmpeg (open, read, seek,
/// decode audio and text subtitles, close), bounded queues of ready sample buffers, and two serial
/// queues that feed Apple's video and audio renderers from them. The video feed decodes with
/// VideoToolbox (`VideoDecoder`) and hands the renderer finished frames, a little ahead of the
/// clock. A blocking network read never starves the renderers while data is queued.
///
/// Seeks are numbered (`generation`): a seek clears the queues and flushes the renderers, and
/// anything produced for an older generation is dropped. The engine (main actor) drives the clock
/// (`AVSampleBufferRenderSynchronizer`) and reads `status()`.
final class NativePipeline: @unchecked Sendable {
    struct OpenInfo: Sendable {
        let duration: TimeInterval?
        let streams: [Demuxer.Stream]
        let videoIndex: Int32?
        let videoCodec: String?
        let isDolbyVision: Bool
        let convertsProfile7: Bool
        /// Why the plan's Dolby Vision is played as its base layer instead (`VideoFormat.dolbyVisionLoss`).
        let dolbyVisionLoss: String?
        /// What the video renderer is given (for tvOS display criteria).
        let videoFormat: FormatDescriptionBox?
        /// Frames per second, from the stream.
        let frameRate: Double?
    }

    struct FormatDescriptionBox: @unchecked Sendable {   // Format descriptions are immutable.
        let description: CMVideoFormatDescription
    }

    struct Status {
        /// How far the active streams are demuxed (playback time).
        let bufferedUntil: TimeInterval
        let endOfFile: Bool
        /// The end of the last sample of the active streams, once the end of the file is reached.
        let endTime: TimeInterval
        let failure: PlaybackError?
        /// Profile 7 RPUs that couldn't be converted (and were dropped) so far.
        let failedRPUs: Int
        /// Counters since opening, for the playback trace (`NativeEngine.engineLog`).
        let trace: TraceCounters
    }

    struct TraceCounters: Equatable {
        /// Shown frames handed to the video renderer.
        var videoEnqueued = 0
        /// Of those, frames handed over after their presentation time had passed on the clock.
        var videoLate = 0
        /// Frames the video decoder refused (corrupt data).
        var videoDecodeFailures = 0
        /// The worst lateness so far (seconds).
        var worstLateness: TimeInterval = 0
        /// Bytes of packets read from the file.
        var bytesRead = 0
        /// Seconds of video and audio waiting in the queues now.
        var videoQueued: TimeInterval = 0
        var audioQueued: TimeInterval = 0
    }

    /// The clock the renderers follow, for spotting late frames (thread-safe).
    struct Clock: @unchecked Sendable {
        let synchronizer: AVSampleBufferRenderSynchronizer
        var now: (time: TimeInterval, rate: Float) { (synchronizer.currentTime().seconds, synchronizer.rate) }
    }

    enum Event: Sendable {
        case opened(OpenInfo)
        case openFailed(PlaybackError)
        /// The first frame at or after the seek target of `generation` was handed to its renderer.
        case prerolled(generation: Int)
        case failed(PlaybackError)
    }

    private struct Item {
        let buffer: CMSampleBuffer
        let start: TimeInterval
        let end: TimeInterval
        let bytes: Int
        let hidden: Bool
        let generation: Int
        /// Audio only: the audio generation (track switches and delay changes restart the audio alone).
        var audioGeneration = 0
    }

    /// One audio stream's output: decoded to PCM, or compressed for the system (AC3/EAC3).
    private enum AudioOutput {
        case decoded(AudioDecoder)
        case compressed(CompressedAudio)

        func buffers(_ packet: UnsafePointer<AVPacket>?, from: TimeInterval?, delay: TimeInterval) -> [(buffer: CMSampleBuffer, end: TimeInterval)] {
            switch self {
            case let .decoded(decoder): decoder.decode(packet, from: from, delay: delay)
            case let .compressed(compressed): packet.flatMap { compressed.sampleBuffer($0, from: from, delay: delay) }.map { [$0] } ?? []
            }
        }

        func flush() {
            if case let .decoded(decoder) = self { decoder.flush() }
        }
    }

    /// How much each queue holds before the demux thread waits, and a memory cap over both.
    static let queueTarget: TimeInterval = 6
    static let maxQueuedBytes = 96 * 1024 * 1024
    /// How far ahead of the clock decoded frames go to the renderer (decoded 4K is ~25 MB a frame).
    static let decodedLead: TimeInterval = 0.5

    let videoRenderer: AVSampleBufferVideoRenderer
    let audioRenderer: AVSampleBufferAudioRenderer
    let cues = SubtitleCueStore()
    /// Styled ASS/SSA: the file's ASS streams and fonts, and sidecar .ass files (`ASSSubtitles`).
    let ass = ASSSubtitles()
    private let plan: PlaybackPlan?
    /// Codecs handed to the system compressed (the plan's `compressedAudio`; both without a plan).
    private let compressedCodecs: Set<AVCodecID>
    private let onEvent: @Sendable (Event) -> Void
    private let interrupt = InterruptFlag()
    private let videoFeed = DispatchQueue(label: "app.streamarr.native.video-feed", qos: .userInteractive)
    // Video feed queue only.
    private let decoder = VideoDecoder()
    /// Decoded frames in presentation order, not yet with the renderer.
    private var decodedFrames: [(frame: VideoDecoder.Frame, generation: Int)] = []
    /// The decoder's held frames were drained at the end of the file, for this generation.
    private var drainedGeneration: Int?
    private var leadRetryScheduled = false
    private var reportedDecodeFailures = 0
    private let audioFeed = DispatchQueue(label: "app.streamarr.native.audio-feed", qos: .userInteractive)
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Native")

    // Guarded by `condition`.
    private let condition = NSCondition()
    private var generation = 0
    private var pendingSeek: TimeInterval?
    /// The demux thread took `pendingSeek` and is seeking (a blocking network call).
    private var seeking = false
    private var stopRequested = false
    private var videoQueue: [Item] = []
    private var audioQueue: [Item] = []
    private var queuedBytes = 0
    private var videoQueued: TimeInterval = 0
    private var audioQueued: TimeInterval = 0
    private var videoDemuxedUntil: TimeInterval = 0
    private var audioDemuxedUntil: TimeInterval = 0
    private var endOfFile = false
    private var failure: PlaybackError?
    private var activeAudio: Int32?
    private var audioDelay: TimeInterval = 0
    private var displayFrom: TimeInterval?
    /// Audio starts here (the seek target, or a track switch's resync point).
    private var audioFrom: TimeInterval?
    private var audioGeneration = 0
    /// An audio-only restart at this time: the demux thread re-reads from there for the new audio.
    private var pendingAudioResync: TimeInterval?
    /// Until the restarted audio arrives, buffering is judged by video alone.
    private var audioResyncing = false
    /// While re-reading for an audio restart, video packets up to here (decode time) are queued already.
    private var videoSkipThrough: TimeInterval?
    private var lastVideoDecodeTime: TimeInterval = -.greatestFiniteMagnitude
    private var prerollGeneration: Int?
    private var videoKickPending = false
    private var audioKickPending = false
    private var hasVideo = false
    private var failedRPUs = 0
    private var loggedRPUFailure = false
    private var trace = TraceCounters()
    private let clock: Clock?
    /// Audio streams that can't be played (no decoder): they never produce samples.
    private var unplayableAudio: Set<Int32> = []

    /// Network files go through a read-ahead cache (minutes of buffer, measured speed); nil for
    /// local files, or when it couldn't be created (libavformat's own HTTP then).
    let cache: ReadAheadCache?
    /// Guarded by `condition`: the file's average bitrate, for turning cached bytes into seconds.
    private var fileBitRate: Int64?

    /// ASS/SSA streams are rendered by libass (pictures); off, they decode as plain text.
    let styledASS: Bool

    init(videoRenderer: AVSampleBufferVideoRenderer, audioRenderer: AVSampleBufferAudioRenderer, plan: PlaybackPlan?,
         clock: Clock? = nil, cacheURL: URL? = nil, headers: [String: String] = [:], styledASS: Bool = true,
         onEvent: @escaping @Sendable (Event) -> Void) {
        self.styledASS = styledASS
        if let cacheURL, !cacheURL.isFileURL, NativePipeline.usesReadAhead {
            cache = try? ReadAheadCache(url: cacheURL, headers: headers, configuration: Self.cacheConfiguration())
        } else {
            cache = nil
        }
        self.clock = clock
        self.videoRenderer = videoRenderer
        self.audioRenderer = audioRenderer
        self.plan = plan
        let formats = plan?.compressedAudio ?? [.ac3, .eac3]
        compressedCodecs = Set(formats.map { $0 == .ac3 ? AV_CODEC_ID_AC3 : AV_CODEC_ID_EAC3 })
        self.onEvent = onEvent
    }

    /// Off only to compare against libavformat's own HTTP reading.
    nonisolated(unsafe) static var usesReadAhead = true
    /// The cache's URLSession setup (tests serve files through a URLProtocol).
    nonisolated(unsafe) static var cacheConfiguration: @Sendable () -> URLSessionConfiguration = { .default }

    /// Seconds of the file downloaded ahead of the playback position, beyond what is demuxed.
    /// nil without a cache or a known bitrate.
    func cachedAhead() -> TimeInterval? {
        guard let cache else { return nil }
        let bitRate = condition.withLock { fileBitRate }
        guard let bitRate, bitRate > 0 else { return nil }
        return Double(cache.bytesAhead) * 8 / Double(bitRate)
    }

    // MARK: Control (any thread)

    /// Starts the demux thread, which opens `url` and reports `.opened` or `.openFailed`.
    func start(url: URL, headers: [String: String], audio: @escaping @Sendable (OpenInfo) -> Int32?) {
        let thread = Thread { [self] in run(url: url, headers: headers, chooseAudio: audio) }
        thread.name = "Streamarr native demux"
        thread.qualityOfService = .userInitiated
        thread.start()
        videoRenderer.requestMediaDataWhenReady(on: videoFeed) { [weak self] in self?.feedVideo() }
        audioRenderer.requestMediaDataWhenReady(on: audioFeed) { [weak self] in self?.feedAudio() }
    }

    /// Clears everything queued, flushes the renderers and has the demux thread seek. Returns the
    /// seek's generation; `.prerolled(generation:)` follows when the target frame is with its renderer.
    func requestSeek(to time: TimeInterval) -> Int {
        condition.lock()
        generation += 1
        let current = generation
        pendingSeek = max(0, time)
        pendingAudioResync = nil
        audioResyncing = false
        videoSkipThrough = nil
        clearQueues()
        videoDemuxedUntil = time
        audioDemuxedUntil = time
        endOfFile = false
        prerollGeneration = current
        condition.broadcast()
        condition.unlock()
        // On the feed queues, so a sample being enqueued right now is flushed too.
        videoFeed.sync {
            videoRenderer.flush()
            decoder.flush()
            decodedFrames.removeAll()
            drainedGeneration = nil
        }
        audioFeed.sync { audioRenderer.flush() }
        return current
    }

    /// Restarts the audio alone at `time` with `index` (nil: no audio) and `delay`. Queued video keeps
    /// playing; the file is re-read from the keyframe before `time`, skipping video already queued.
    func restartAudio(_ index: Int32?, delay: TimeInterval, at time: TimeInterval) {
        condition.lock()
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
        condition.broadcast()
        condition.unlock()
        audioFeed.sync { audioRenderer.flush() }
    }

    func status() -> Status {
        condition.withLock {
            let audioCounts = audioIsExpected && !audioResyncing
            let active: [TimeInterval] = (hasVideo ? [videoDemuxedUntil] : []) + (audioCounts ? [audioDemuxedUntil] : [])
            return Status(bufferedUntil: active.min() ?? videoDemuxedUntil, endOfFile: endOfFile,
                          endTime: active.max() ?? 0, failure: failure, failedRPUs: failedRPUs,
                          trace: { var trace = trace; trace.videoQueued = videoQueued; trace.audioQueued = audioQueued; return trace }())
        }
    }

    /// Ends the demux thread (interrupting a blocking read) and stops feeding the renderers.
    func stop() {
        interrupt.stop()
        condition.withLock {
            stopRequested = true
            generation += 1
            clearQueues()
            condition.broadcast()
        }
        videoFeed.sync {
            videoRenderer.stopRequestingMediaData()
            videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            decoder.invalidate()
            decodedFrames.removeAll()
        }
        audioFeed.sync {
            audioRenderer.stopRequestingMediaData()
            audioRenderer.flush()
        }
    }

    private func clearQueues() {
        videoQueue.removeAll()
        audioQueue.removeAll()
        queuedBytes = 0
        videoQueued = 0
        audioQueued = 0
    }

    // MARK: Feeding (feed queues)

    /// Decodes queued samples and hands the renderer finished frames, up to `decodedLead` ahead of
    /// the clock.
    private func feedVideo() {
        while videoRenderer.isReadyForMoreMediaData {
            if let next = decodedFrames.first {
                let current = condition.withLock { generation }
                guard next.generation == current else {
                    decodedFrames.removeFirst()
                    continue
                }
                if let clock, next.frame.start > clock.now.time + Self.decodedLead {
                    retryAfterLead()
                    return
                }
                decodedFrames.removeFirst()
                let prerolled = condition.withLock {
                    guard prerollGeneration == current else { return false }
                    prerollGeneration = nil
                    return true
                }
                videoRenderer.enqueue(next.frame.buffer)
                noteEnqueued(start: next.frame.start)
                if prerolled { onEvent(.prerolled(generation: current)) }
                continue
            }

            condition.lock()
            guard !videoQueue.isEmpty else {
                let current = generation
                let ended = endOfFile && drainedGeneration != current
                if !ended { videoKickPending = false }
                condition.unlock()
                guard ended else { return }
                // End of the file: the frames the decoder still holds for reordering.
                drainedGeneration = current
                decodedFrames += decoder.drain().map { ($0, current) }
                continue
            }
            let item = videoQueue.removeFirst()
            queuedBytes -= item.bytes
            videoQueued -= item.end - item.start
            let current = generation
            condition.signal()
            condition.unlock()
            guard item.generation == current else { continue }
            do {
                decodedFrames += try decoder.decode(item.buffer, show: !item.hidden).map { ($0, current) }
            } catch {
                report(.engine(String(describing: error)))
                return
            }
            if decoder.failedFrames != reportedDecodeFailures {
                reportedDecodeFailures = decoder.failedFrames
                condition.withLock { trace.videoDecodeFailures = reportedDecodeFailures }
            }
        }
    }

    /// The next frame is further ahead than `decodedLead`: try again shortly (the renderer may not
    /// ask again while it is still ready for more).
    private func retryAfterLead() {
        guard !leadRetryScheduled else { return }
        leadRetryScheduled = true
        videoFeed.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            leadRetryScheduled = false
            feedVideo()
        }
    }

    private func feedAudio() {
        while audioRenderer.isReadyForMoreMediaData {
            condition.lock()
            guard !audioQueue.isEmpty else {
                audioKickPending = false
                condition.unlock()
                return
            }
            let item = audioQueue.removeFirst()
            queuedBytes -= item.bytes
            audioQueued -= item.end - item.start
            let current = generation
            let valid = item.generation == current && item.audioGeneration == audioGeneration
            // Without video, the first audio after the target is the preroll.
            let prerolled = !hasVideo && valid && prerollGeneration == current
            if prerolled { prerollGeneration = nil }
            condition.signal()
            condition.unlock()
            guard valid else { continue }
            audioRenderer.enqueue(item.buffer)
            if prerolled { onEvent(.prerolled(generation: current)) }
        }
    }

    /// Counts a shown frame for the trace, and whether it reached the renderer too late to be shown on time.
    private func noteEnqueued(start: TimeInterval) {
        let lateness = clock.map { clock -> TimeInterval in
            let now = clock.now
            return now.rate > 0 ? now.time - start : 0
        } ?? 0
        condition.withLock {
            trace.videoEnqueued += 1
            if lateness > 0 {
                trace.videoLate += 1
                trace.worstLateness = max(trace.worstLateness, lateness)
            }
        }
    }

    /// Called with the lock held after appending.
    private func kickFeeders(video: Bool, audio: Bool) {
        if video, !videoKickPending {
            videoKickPending = true
            videoFeed.async { [weak self] in self?.feedVideo() }
        }
        if audio, !audioKickPending {
            audioKickPending = true
            audioFeed.async { [weak self] in self?.feedAudio() }
        }
    }

    // MARK: Demux thread

    private func run(url: URL, headers: [String: String], chooseAudio: @Sendable (OpenInfo) -> Int32?) {
        let demuxer = Demuxer(interrupt: interrupt)
        defer { cache?.close() }
        var videoFormat: VideoFormat?
        var videoStream: Demuxer.Stream?
        do {
            try demuxer.open(url: url, headers: headers, timeout: 30, cache: cache)
            condition.withLock { fileBitRate = demuxer.bitRate ?? demuxer.duration.flatMap { duration in
                cache?.size(timeout: 0).map { Int64(Double($0) * 8 / max(duration, 1)) }
            } }
            videoStream = demuxer.streams.first { $0.kind == .video && !$0.isAttachedPicture }
            if let videoStream, let parameters = demuxer.parameters(of: videoStream.index) {
                let rate = demuxer.context!.pointee.streams[Int(videoStream.index)]!.pointee.avg_frame_rate
                do {
                    videoFormat = try VideoFormat.make(parameters: parameters, frameRate: rate, plan: plan?.video)
                } catch VideoFormat.FormatError.missingParameterSets {
                    // Parameter sets only in-band: take them from the first packet. The engine seeks
                    // right after opening, so the packets read here aren't lost.
                    let record = try Self.configurationFromFirstPacket(demuxer, stream: videoStream, parameters: parameters)
                    do {
                        videoFormat = try VideoFormat.make(parameters: parameters, frameRate: rate, plan: plan?.video, configuration: record)
                    } catch let VideoFormat.FormatError.unsupported(reason) {
                        throw PlaybackError.unsupported(reason)
                    }
                } catch let VideoFormat.FormatError.unsupported(reason) {
                    throw PlaybackError.unsupported(reason)
                }
            }
        } catch let error as PlaybackError {
            demuxer.close()
            onEvent(.openFailed(error))
            return
        } catch {
            demuxer.close()
            onEvent(.openFailed(.cannotOpen(error.localizedDescription)))
            return
        }
        let info = OpenInfo(duration: demuxer.duration, streams: demuxer.streams, videoIndex: videoStream?.index,
                            videoCodec: videoFormat?.codecName, isDolbyVision: videoFormat?.isDolbyVision ?? false,
                            convertsProfile7: videoFormat?.convertsProfile7 ?? false,
                            dolbyVisionLoss: videoFormat?.dolbyVisionLoss,
                            videoFormat: videoFormat.map { FormatDescriptionBox(description: $0.description) },
                            frameRate: videoFormat?.frameRate)
        let initialAudio = chooseAudio(info)
        condition.withLock {
            hasVideo = videoFormat != nil
            if activeAudio == nil { activeAudio = initialAudio }
        }
        onEvent(.opened(info))

        var audioOutputs: [Int32: AudioOutput] = [:]
        var failedAudio: Set<Int32> = []
        var subtitleDecoders: [Int32: TextSubtitleDecoder] = [:]
        var bitmapDecoders: [Int32: BitmapSubtitleDecoder] = [:]
        let videoSize = videoFormat.map { format -> CGSize in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.description)
            return CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        }
        var assStreams: [Int32: Demuxer.Stream] = [:]
        // ASS goes to libass only where the app draws its pictures; elsewhere it's plain text.
        let styledStreams = styledASS
            ? demuxer.streams.filter { $0.kind == .subtitle && [AV_CODEC_ID_ASS, AV_CODEC_ID_SSA].contains($0.codecID) }
            : []
        // Attached fonts are copied into libass: only for files that have styled subtitles.
        ass.prepare(fonts: styledStreams.isEmpty ? [] : demuxer.fontAttachments(), videoSize: videoSize)
        for stream in demuxer.streams where stream.kind == .subtitle {
            guard let parameters = demuxer.parameters(of: stream.index) else { continue }
            if styledStreams.contains(where: { $0.index == stream.index }) {
                ass.addEmbedded(stream.index, header: demuxer.extradata(of: stream.index))
                assStreams[stream.index] = stream
            } else if let decoder = TextSubtitleDecoder(parameters: parameters, timeBase: stream.timeBase, startTime: demuxer.startTime) {
                subtitleDecoders[stream.index] = decoder
            } else if let decoder = BitmapSubtitleDecoder(parameters: parameters, timeBase: stream.timeBase,
                                                          startTime: demuxer.startTime, videoSize: videoSize) {
                bitmapDecoders[stream.index] = decoder
            }
        }
        var packet = av_packet_alloc()
        defer {
            av_packet_free(&packet)
            demuxer.close()
        }
        guard let packet else { return }

        while true {
            condition.lock()
            while !stopRequested, pendingSeek == nil, pendingAudioResync == nil, endOfFile || queuesFull() {
                condition.wait(until: Date().addingTimeInterval(0.25))
            }
            if stopRequested { condition.unlock(); return }
            if let target = pendingSeek {
                pendingSeek = nil
                seeking = true
                let seekGeneration = generation
                condition.unlock()
                do {
                    try demuxer.seek(to: target, keyframesOf: videoStream?.index)
                } catch is CancellationError {
                    return
                } catch {
                    condition.withLock { seeking = false }
                    report(error as? PlaybackError ?? .engine(error.localizedDescription))
                    return
                }
                audioOutputs.values.forEach { $0.flush() }
                subtitleDecoders.values.forEach { $0.flush() }
                bitmapDecoders.values.forEach { $0.flush() }
                condition.withLock {
                    seeking = false
                    if generation == seekGeneration {
                        displayFrom = target
                        audioFrom = target
                        lastVideoDecodeTime = -.greatestFiniteMagnitude
                    }
                }
                continue
            }
            if let resync = pendingAudioResync {
                pendingAudioResync = nil
                let resyncGeneration = generation
                condition.unlock()
                do {
                    try demuxer.seek(to: resync, keyframesOf: videoStream?.index)
                } catch is CancellationError {
                    return
                } catch {
                    report(error as? PlaybackError ?? .engine(error.localizedDescription))
                    return
                }
                audioOutputs.values.forEach { $0.flush() }
                bitmapDecoders.values.forEach { $0.flush() }   // A display set cut by the jump must not merge with the next.
                condition.withLock { if generation == resyncGeneration { audioFrom = resync } }
                continue
            }
            let readGeneration = generation
            let readAudioGeneration = audioGeneration
            let audioIndex = activeAudio
            let delay = audioDelay
            let from = displayFrom
            let fromAudio = audioFrom
            let skipVideoThrough = videoSkipThrough
            condition.unlock()

            let more: Bool
            do {
                more = try demuxer.read(into: packet)
            } catch is CancellationError {
                return
            } catch {
                report(error as? PlaybackError ?? .engine(error.localizedDescription))
                return
            }
            guard more else {
                // End of file: drain the audio decoder, then wait for a seek or stop.
                var drained: [Item] = []
                if let audioIndex, let output = audioOutputs[audioIndex] {
                    drained = output.buffers(nil, from: fromAudio, delay: delay)
                        .map { Self.audioItem($0, generation: readGeneration, audioGeneration: readAudioGeneration) }
                }
                condition.withLock {
                    guard readGeneration == generation, pendingSeek == nil, pendingAudioResync == nil else { return }
                    if readAudioGeneration == audioGeneration { append(audio: drained) }
                    videoSkipThrough = nil
                    endOfFile = true
                    // A seek past the last frame: nothing more will arrive.
                    if prerollGeneration == generation {
                        prerollGeneration = nil
                        onEvent(.prerolled(generation: generation))
                    }
                    kickFeeders(video: true, audio: true)
                }
                continue
            }
            defer { av_packet_unref(packet) }
            let size = Int(packet.pointee.size)
            condition.withLock { trace.bytesRead += size }
            let index = packet.pointee.stream_index
            guard let stream = demuxer.streams.first(where: { $0.index == index }) else { continue }

            if index == videoStream?.index, let videoFormat {
                // Re-reading for an audio restart: what is queued already is skipped (by decode
                // time, which only increases, so reordered frames aren't lost).
                if let skipVideoThrough, let decodeTime = Self.decodeTime(packet, stream: stream, startTime: demuxer.startTime),
                   decodeTime <= skipVideoThrough + 0.0001 { continue }
                var packetFailedRPUs = 0
                let sample = videoFormat.sampleBuffer(packet, timeBase: stream.timeBase, startTime: demuxer.startTime,
                                                      displayFrom: from, failedRPUs: &packetFailedRPUs)
                if packetFailedRPUs > 0 {
                    let first = condition.withLock {
                        failedRPUs += packetFailedRPUs
                        defer { loggedRPUFailure = true }
                        return !loggedRPUFailure
                    }
                    if first { Self.logger.error("Dolby Vision profile 7 RPU couldn't be converted; dropped") }
                }
                guard let sample else { continue }
                let start = CMSampleBufferGetPresentationTimeStamp(sample.buffer).seconds
                let decodeTime = Self.decodeTime(packet, stream: stream, startTime: demuxer.startTime) ?? start
                let hidden = from.map { start < $0 - 0.001 } ?? false
                let item = Item(buffer: sample.buffer, start: start, end: sample.end, bytes: Int(packet.pointee.size),
                                hidden: hidden, generation: readGeneration)
                condition.withLock {
                    guard readGeneration == generation, pendingSeek == nil, pendingAudioResync == nil else { return }
                    videoSkipThrough = nil
                    videoQueue.append(item)
                    queuedBytes += item.bytes
                    videoQueued += item.end - item.start
                    videoDemuxedUntil = max(videoDemuxedUntil, item.end)
                    lastVideoDecodeTime = max(lastVideoDecodeTime, decodeTime)
                    kickFeeders(video: true, audio: false)
                }
            } else if index == audioIndex {
                if audioOutputs[index] == nil, !failedAudio.contains(index), let parameters = demuxer.parameters(of: index) {
                    do {
                        if compressedCodecs.contains(parameters.pointee.codec_id) {
                            audioOutputs[index] = .compressed(try CompressedAudio(parameters: parameters, timeBase: stream.timeBase,
                                                                                  startTime: demuxer.startTime))
                        } else {
                            audioOutputs[index] = .decoded(try AudioDecoder(parameters: parameters, timeBase: stream.timeBase,
                                                                            startTime: demuxer.startTime))
                        }
                    } catch {
                        failedAudio.insert(index)
                        condition.withLock { unplayableAudio.insert(index) }
                        Self.logger.error("No audio for stream \(index): \(String(describing: error), privacy: .public)")
                    }
                }
                guard let output = audioOutputs[index] else { continue }
                let items = output.buffers(packet, from: fromAudio, delay: delay)
                    .map { Self.audioItem($0, generation: readGeneration, audioGeneration: readAudioGeneration) }
                guard !items.isEmpty else { continue }
                condition.withLock {
                    guard readGeneration == generation, readAudioGeneration == audioGeneration, pendingSeek == nil,
                          pendingAudioResync == nil else { return }
                    append(audio: items)
                    audioResyncing = false
                    kickFeeders(video: false, audio: true)
                }
            } else if let stream = assStreams[index] {
                if let data = packet.pointee.data, let start = FFmpeg.seconds(packet.pointee.pts, stream.timeBase) {
                    let duration = FFmpeg.seconds(packet.pointee.duration, stream.timeBase) ?? 0
                    ass.process(index, data: data, size: Int(packet.pointee.size), start: start - demuxer.startTime, duration: duration)
                }
            } else if let decoder = subtitleDecoders[index], let cue = decoder.decode(packet) {
                cues.insert(cue, stream: index)
            } else if let decoder = bitmapDecoders[index], let event = decoder.decode(packet) {
                switch event {
                case let .show(cue):
                    cues.close(stream: index, at: cue.start)
                    cues.insert(cue, stream: index)
                case let .clear(time):
                    cues.close(stream: index, at: time)
                }
            }
        }
    }

    private static func audioItem(_ decoded: (buffer: CMSampleBuffer, end: TimeInterval), generation: Int, audioGeneration: Int) -> Item {
        Item(buffer: decoded.buffer, start: CMSampleBufferGetPresentationTimeStamp(decoded.buffer).seconds, end: decoded.end,
             bytes: CMSampleBufferGetTotalSampleSize(decoded.buffer), hidden: false, generation: generation,
             audioGeneration: audioGeneration)
    }

    private static func decodeTime(_ packet: UnsafePointer<AVPacket>, stream: Demuxer.Stream, startTime: TimeInterval) -> TimeInterval? {
        (FFmpeg.seconds(packet.pointee.dts, stream.timeBase) ?? FFmpeg.seconds(packet.pointee.pts, stream.timeBase)).map { $0 - startTime }
    }

    /// An `hvcC` with the VPS/SPS/PPS of the stream's first packets (up to 300 packets are read).
    private static func configurationFromFirstPacket(_ demuxer: Demuxer, stream: Demuxer.Stream,
                                                     parameters: UnsafePointer<AVCodecParameters>) throws -> Data {
        guard let extradata = parameters.pointee.extradata else { throw PlaybackError.unsupported("HEVC without an hvcC record") }
        let header = Data(bytes: extradata, count: Int(parameters.pointee.extradata_size))
        guard let lengthSize = HEVCParameterSets.nalLengthSize(header) else { throw PlaybackError.unsupported("HEVC hvcC is malformed") }
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        guard let packet else { throw PlaybackError.engine("out of memory") }
        var found: [(type: UInt8, unit: [UInt8])] = []
        for _ in 0..<300 {
            guard try demuxer.read(into: packet) else { break }
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == stream.index, let data = packet.pointee.data, packet.pointee.size > 0 else { continue }
            let bytes = [UInt8](UnsafeBufferPointer(start: data, count: Int(packet.pointee.size)))
            found += HEVCParameterSets.units(inAccessUnit: bytes, nalLengthSize: lengthSize) ?? []
            if let record = HEVCParameterSets.configuration(header: header, units: found) { return record }
        }
        throw PlaybackError.unsupported("HEVC stream without parameter sets")
    }

    /// With the lock held.
    private func append(audio items: [Item]) {
        for item in items {
            audioQueue.append(item)
            queuedBytes += item.bytes
            audioQueued += item.end - item.start
            audioDemuxedUntil = max(audioDemuxedUntil, item.end)
        }
    }

    /// With the lock held. Full when every active queue holds its target, or memory is at the cap.
    private func queuesFull() -> Bool {
        if queuedBytes >= Self.maxQueuedBytes { return true }
        let videoFull = !hasVideo || videoQueued >= Self.queueTarget
        let audioFull = !audioIsExpected || audioQueued >= Self.queueTarget
        return videoFull && audioFull
    }

    /// With the lock held. Whether the active audio is still arriving, so buffering waits for it.
    /// Not when it can't be played, nor when it has fallen far behind the video (a track that ended
    /// early, or a long gap in it): waiting for it would stall playback for good, since the video
    /// queue fills up and the paused renderers drain nothing.
    private var audioIsExpected: Bool {
        guard let activeAudio, !unplayableAudio.contains(activeAudio) else { return false }
        if audioResyncing || !hasVideo { return true }
        return videoDemuxedUntil - audioDemuxedUntil <= Self.queueTarget && queuedBytes < Self.maxQueuedBytes
    }

    private func report(_ error: PlaybackError) {
        Self.logger.error("Native playback failed: \(String(describing: error), privacy: .public)")
        condition.withLock { failure = error }
        onEvent(.failed(error))
    }
}
