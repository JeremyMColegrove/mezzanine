import AVFoundation
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import MediaCore
import os

/// The demux thread's body: owns FFmpeg (open, read, seek, decode audio and subtitles, close) and
/// fills the queues in `SampleQueues` until it's stopped. A blocking network read here never starves
/// the renderers while data is queued (the feeds run on their own queues).
final class DemuxLoop: @unchecked Sendable {   // Runs on its one thread; shared state goes through `queues`.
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

    private let queues: SampleQueues
    private let events: PipelineEvents
    private let interrupt: InterruptFlag
    private let cache: ReadAheadCache?
    private let plan: PlaybackPlan?
    /// Codecs handed to the system compressed (the plan's `compressedAudio`).
    private let compressedCodecs: Set<AVCodecID>
    private let styledASS: Bool
    private let cues: SubtitleCueStore
    private let ass: ASSSubtitles
    private let videoFeed: VideoFeed
    private let audioFeed: AudioFeed
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Native")

    init(queues: SampleQueues, events: PipelineEvents, interrupt: InterruptFlag, cache: ReadAheadCache?, plan: PlaybackPlan?,
         compressedCodecs: Set<AVCodecID>, styledASS: Bool, cues: SubtitleCueStore, ass: ASSSubtitles,
         videoFeed: VideoFeed, audioFeed: AudioFeed) {
        self.queues = queues
        self.events = events
        self.interrupt = interrupt
        self.cache = cache
        self.plan = plan
        self.compressedCodecs = compressedCodecs
        self.styledASS = styledASS
        self.cues = cues
        self.ass = ass
        self.videoFeed = videoFeed
        self.audioFeed = audioFeed
    }

    /// With the lock held, after appending: wakes the feeds that got new samples.
    private func kick(_ state: inout PipelineState, video: Bool, audio: Bool) {
        if video, state.claimKick(video: true) { videoFeed.kick() }
        if audio, state.claimKick(video: false) { audioFeed.kick() }
    }

    // MARK: Opening

    private struct Opened {
        let info: NativePipeline.OpenInfo
        let videoStream: Demuxer.Stream?
        let videoFormat: VideoFormat?
    }

    /// Opens the file and works out the video format. Throws `PlaybackError`.
    private func open(_ demuxer: Demuxer, url: URL, headers: [String: String]) throws -> Opened {
        try demuxer.open(url: url, headers: headers, timeout: 30, cache: cache)
        let bitRate = demuxer.bitRate ?? demuxer.duration.flatMap { duration in
            cache?.size(timeout: 0).map { Int64(Double($0) * 8 / max(duration, 1)) }
        }
        queues.locked { $0.fileBitRate = bitRate }
        let videoStream = demuxer.streams.first { $0.kind == .video && !$0.isAttachedPicture }
        var videoFormat: VideoFormat?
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
        let info = NativePipeline.OpenInfo(duration: demuxer.duration, streams: demuxer.streams, videoIndex: videoStream?.index,
                                           videoCodec: videoFormat?.codecName, isDolbyVision: videoFormat?.isDolbyVision ?? false,
                                           convertsProfile7: videoFormat?.convertsProfile7 ?? false,
                                           dolbyVisionLoss: videoFormat?.dolbyVisionLoss,
                                           videoFormat: videoFormat.map { NativePipeline.FormatDescriptionBox(description: $0.description) },
                                           frameRate: videoFormat?.frameRate,
                                           output: videoFormat.map { format in
                                               videoFeed.configure(input: FrameFormat(format.description, frameRate: format.frameRate,
                                                                                      isDolbyVision: format.isDolbyVision))
                                           },
                                           chapters: demuxer.chapters)
        return Opened(info: info, videoStream: videoStream, videoFormat: videoFormat)
    }

    // MARK: The loop

    func run(url: URL, headers: [String: String], chooseAudio: @Sendable (NativePipeline.OpenInfo) -> Int32?) {
        let demuxer = Demuxer(interrupt: interrupt)
        defer { cache?.close() }
        let opened: Opened
        do {
            opened = try open(demuxer, url: url, headers: headers)
        } catch let error as PlaybackError {
            demuxer.close()
            events.send(.openFailed(error))
            return
        } catch {
            demuxer.close()
            events.send(.openFailed(.cannotOpen(error.localizedDescription)))
            return
        }
        let videoStream = opened.videoStream
        let videoFormat = opened.videoFormat
        let initialAudio = chooseAudio(opened.info)
        queues.locked { state in
            state.hasVideo = videoFormat != nil
            if state.activeAudio == nil { state.activeAudio = initialAudio }
        }
        events.send(.opened(opened.info))

        var audioOutputs: [Int32: AudioOutput] = [:]
        var failedAudio: Set<Int32> = []
        let videoSize = videoFormat.map { format -> CGSize in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.description)
            return CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        }
        let subtitles = SubtitleSinks(demuxer: demuxer, styledASS: styledASS, videoSize: videoSize, cues: cues, ass: ass)
        var packet = av_packet_alloc()
        defer {
            av_packet_free(&packet)
            demuxer.close()
        }
        guard let packet else { return }

        while true {
            let context: PipelineState.ReadContext
            switch queues.nextWork() {
            case .stop:
                return
            case let .seek(target, seekGeneration):
                do {
                    try demuxer.seek(to: target, keyframesOf: videoStream?.index)
                } catch is CancellationError {
                    return
                } catch {
                    queues.locked { $0.seeking = false }
                    events.failed(error as? PlaybackError ?? .engine(error.localizedDescription))
                    return
                }
                audioOutputs.values.forEach { $0.flush() }
                subtitles.flush()
                queues.locked { $0.finishSeek(to: target, generation: seekGeneration) }
                continue
            case let .resyncAudio(resync, resyncGeneration):
                do {
                    try demuxer.seek(to: resync, keyframesOf: videoStream?.index)
                } catch is CancellationError {
                    return
                } catch {
                    events.failed(error as? PlaybackError ?? .engine(error.localizedDescription))
                    return
                }
                audioOutputs.values.forEach { $0.flush() }
                subtitles.flushBitmaps()
                queues.locked { state in if state.generation == resyncGeneration { state.audioFrom = resync } }
                continue
            case let .read(readContext):
                context = readContext
            }

            let more: Bool
            do {
                more = try demuxer.read(into: packet)
            } catch is CancellationError {
                return
            } catch {
                events.failed(error as? PlaybackError ?? .engine(error.localizedDescription))
                return
            }
            guard more else {
                // End of file: drain the audio decoder, then wait for a seek or stop.
                var drained: [PipelineItem] = []
                if let audioIndex = context.audioIndex, let output = audioOutputs[audioIndex] {
                    drained = output.buffers(nil, from: context.audioFrom, delay: context.audioDelay)
                        .map { Self.audioItem($0, context: context) }
                }
                queues.locked { state in
                    guard state.accepts(context) else { return }
                    if let prerolled = state.reachedEnd(context, drainedAudio: drained) {
                        events.send(.prerolled(generation: prerolled))
                    }
                    kick(&state, video: true, audio: true)
                }
                continue
            }
            defer { av_packet_unref(packet) }
            let size = Int(packet.pointee.size)
            queues.locked { $0.trace.bytesRead += size }
            let index = packet.pointee.stream_index
            guard let stream = demuxer.streams.first(where: { $0.index == index }) else { continue }

            if index == videoStream?.index, let videoFormat {
                queueVideo(packet, stream: stream, format: videoFormat, startTime: demuxer.startTime, context: context)
            } else if index == context.audioIndex {
                if audioOutputs[index] == nil, !failedAudio.contains(index), let parameters = demuxer.parameters(of: index) {
                    do {
                        audioOutputs[index] = try makeAudioOutput(parameters, stream: stream, startTime: demuxer.startTime)
                    } catch {
                        failedAudio.insert(index)
                        queues.locked { _ = $0.unplayableAudio.insert(index) }
                        Self.logger.error("No audio for stream \(index): \(String(describing: error), privacy: .public)")
                    }
                }
                guard let output = audioOutputs[index] else { continue }
                let items = output.buffers(packet, from: context.audioFrom, delay: context.audioDelay)
                    .map { Self.audioItem($0, context: context) }
                guard !items.isEmpty else { continue }
                queues.locked { state in
                    guard state.accepts(context), context.audioGeneration == state.audioGeneration else { return }
                    state.append(audio: items)
                    state.audioResyncing = false
                    kick(&state, video: false, audio: true)
                }
            } else {
                subtitles.consume(packet)
            }
        }
    }

    private func makeAudioOutput(_ parameters: UnsafePointer<AVCodecParameters>, stream: Demuxer.Stream,
                                 startTime: TimeInterval) throws -> AudioOutput {
        if compressedCodecs.contains(parameters.pointee.codec_id) {
            return .compressed(try CompressedAudio(parameters: parameters, timeBase: stream.timeBase, startTime: startTime))
        }
        return .decoded(try AudioDecoder(parameters: parameters, timeBase: stream.timeBase, startTime: startTime))
    }

    private func queueVideo(_ packet: UnsafeMutablePointer<AVPacket>, stream: Demuxer.Stream, format: VideoFormat,
                            startTime: TimeInterval, context: PipelineState.ReadContext) {
        // Re-reading for an audio restart: what is queued already is skipped (by decode time, which
        // only increases, so reordered frames aren't lost).
        if let skipThrough = context.skipVideoThrough, let decodeTime = Self.decodeTime(packet, stream: stream, startTime: startTime),
           decodeTime <= skipThrough + 0.0001 { return }
        var packetFailedRPUs = 0
        let sample = format.sampleBuffer(packet, timeBase: stream.timeBase, startTime: startTime,
                                         displayFrom: context.displayFrom, failedRPUs: &packetFailedRPUs)
        if packetFailedRPUs > 0 {
            let first = queues.locked { state in
                state.failedRPUs += packetFailedRPUs
                defer { state.loggedRPUFailure = true }
                return !state.loggedRPUFailure
            }
            if first { Self.logger.error("Dolby Vision profile 7 RPU couldn't be converted; dropped") }
        }
        guard let sample else { return }
        let start = CMSampleBufferGetPresentationTimeStamp(sample.buffer).seconds
        let decodeTime = Self.decodeTime(packet, stream: stream, startTime: startTime) ?? start
        let hidden = context.displayFrom.map { start < $0 - 0.001 } ?? false
        let item = PipelineItem(buffer: sample.buffer, start: start, end: sample.end, bytes: Int(packet.pointee.size),
                                hidden: hidden, generation: context.generation)
        queues.locked { state in
            guard state.accepts(context) else { return }
            state.append(video: item, decodeTime: decodeTime)
            kick(&state, video: true, audio: false)
        }
    }

    private static func audioItem(_ decoded: (buffer: CMSampleBuffer, end: TimeInterval), context: PipelineState.ReadContext) -> PipelineItem {
        PipelineItem(buffer: decoded.buffer, start: CMSampleBufferGetPresentationTimeStamp(decoded.buffer).seconds, end: decoded.end,
                     bytes: CMSampleBufferGetTotalSampleSize(decoded.buffer), hidden: false, generation: context.generation,
                     audioGeneration: context.audioGeneration)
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
}
