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
/// queues that feed Apple's video and audio renderers from them. A blocking network read never
/// starves the renderers while data is queued.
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
    }

    struct Status {
        /// How far the active streams are demuxed (playback time).
        let bufferedUntil: TimeInterval
        let endOfFile: Bool
        /// The end of the last sample of the active streams, once the end of the file is reached.
        let endTime: TimeInterval
        let failure: PlaybackError?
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

    let videoRenderer: AVSampleBufferVideoRenderer
    let audioRenderer: AVSampleBufferAudioRenderer
    let cues = SubtitleCueStore()
    private let plan: PlaybackPlan?
    /// Codecs handed to the system compressed (the plan's `compressedAudio`; both without a plan).
    private let compressedCodecs: Set<AVCodecID>
    private let onEvent: @Sendable (Event) -> Void
    private let interrupt = InterruptFlag()
    private let videoFeed = DispatchQueue(label: "app.streamarr.native.video-feed", qos: .userInteractive)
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
    /// Audio streams that can't be played (no decoder): they never produce samples.
    private var unplayableAudio: Set<Int32> = []

    init(videoRenderer: AVSampleBufferVideoRenderer, audioRenderer: AVSampleBufferAudioRenderer, plan: PlaybackPlan?,
         onEvent: @escaping @Sendable (Event) -> Void) {
        self.videoRenderer = videoRenderer
        self.audioRenderer = audioRenderer
        self.plan = plan
        let formats = plan?.compressedAudio ?? [.ac3, .eac3]
        compressedCodecs = Set(formats.map { $0 == .ac3 ? AV_CODEC_ID_AC3 : AV_CODEC_ID_EAC3 })
        self.onEvent = onEvent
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
        videoFeed.sync { videoRenderer.flush() }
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
                          endTime: active.max() ?? 0, failure: failure)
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

    private func feedVideo() {
        while videoRenderer.isReadyForMoreMediaData {
            condition.lock()
            guard !videoQueue.isEmpty else {
                videoKickPending = false
                condition.unlock()
                return
            }
            let item = videoQueue.removeFirst()
            queuedBytes -= item.bytes
            videoQueued -= item.end - item.start
            let current = generation
            let prerolled = item.generation == current && !item.hidden && prerollGeneration == current
            if prerolled { prerollGeneration = nil }
            condition.signal()
            condition.unlock()
            guard item.generation == current else { continue }
            videoRenderer.enqueue(item.buffer)
            if prerolled { onEvent(.prerolled(generation: current)) }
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
        var videoFormat: VideoFormat?
        var videoStream: Demuxer.Stream?
        do {
            try demuxer.open(url: url, headers: headers, timeout: 30)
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
                            videoCodec: videoFormat?.codecName, isDolbyVision: videoFormat?.isDolbyVision ?? false)
        let initialAudio = chooseAudio(info)
        condition.withLock {
            hasVideo = videoFormat != nil
            if activeAudio == nil { activeAudio = initialAudio }
        }
        onEvent(.opened(info))

        var audioOutputs: [Int32: AudioOutput] = [:]
        var failedAudio: Set<Int32> = []
        var subtitleDecoders: [Int32: TextSubtitleDecoder] = [:]
        for stream in demuxer.streams where stream.kind == .subtitle {
            if let parameters = demuxer.parameters(of: stream.index),
               let decoder = TextSubtitleDecoder(parameters: parameters, timeBase: stream.timeBase, startTime: demuxer.startTime) {
                subtitleDecoders[stream.index] = decoder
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
            let index = packet.pointee.stream_index
            guard let stream = demuxer.streams.first(where: { $0.index == index }) else { continue }

            if index == videoStream?.index, let videoFormat {
                // Re-reading for an audio restart: what is queued already is skipped (by decode
                // time, which only increases, so reordered frames aren't lost).
                if let skipVideoThrough, let decodeTime = Self.decodeTime(packet, stream: stream, startTime: demuxer.startTime),
                   decodeTime <= skipVideoThrough + 0.0001 { continue }
                guard let sample = videoFormat.sampleBuffer(packet, timeBase: stream.timeBase, startTime: demuxer.startTime,
                                                            displayFrom: from) else { continue }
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
            } else if let decoder = subtitleDecoders[index], let cue = decoder.decode(packet) {
                cues.insert(cue, stream: index)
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
