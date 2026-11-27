import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavutil
import Libswresample

/// Decodes one audio stream with FFmpeg to interleaved 32-bit float PCM, keeping the file's channel
/// layout, and wraps it in `CMSampleBuffer`s for `AVSampleBufferAudioRenderer`. Used only on the
/// demux thread. (AC3/EAC3 passthrough comes in the audio step.)
final class AudioDecoder {
    private var context: UnsafeMutablePointer<AVCodecContext>?
    private var resampler: OpaquePointer?
    private var frame: UnsafeMutablePointer<AVFrame>?
    private let timeBase: AVRational
    private let startTime: TimeInterval
    private var formatDescription: CMAudioFormatDescription?
    private var formatKey: (rate: Int32, channels: Int32, mask: UInt64)?
    /// Where the next frame starts when a packet has no timestamp.
    private var nextTime: TimeInterval?

    let codecName: String

    init(parameters: UnsafePointer<AVCodecParameters>, timeBase: AVRational, startTime: TimeInterval) throws {
        self.timeBase = timeBase
        self.startTime = startTime
        codecName = FFmpeg.codecName(parameters.pointee.codec_id)
        guard let codec = avcodec_find_decoder(parameters.pointee.codec_id) else {
            throw PlaybackError.unsupported("no decoder for \(codecName)")
        }
        context = avcodec_alloc_context3(codec)
        guard let context, avcodec_parameters_to_context(context, parameters) >= 0 else {
            throw PlaybackError.engine("audio decoder setup failed")
        }
        context.pointee.pkt_timebase = timeBase
        let result = avcodec_open2(context, codec, nil)
        guard result >= 0 else { throw PlaybackError.unsupported("\(codecName): \(FFmpeg.message(result))") }
        frame = av_frame_alloc()
    }

    deinit {
        av_frame_free(&frame)
        swr_free(&resampler)
        avcodec_free_context(&context)
    }

    func flush() {
        if let context { avcodec_flush_buffers(context) }
        nextTime = nil
    }

    /// Decodes `packet` (nil: drain at the end of the file) into sample buffers.
    /// - Parameters:
    ///   - from: samples before this playback time are dropped (after a seek).
    ///   - delay: added to every timestamp; positive plays the audio later.
    func decode(_ packet: UnsafePointer<AVPacket>?, from: TimeInterval?, delay: TimeInterval) -> [(buffer: CMSampleBuffer, end: TimeInterval)] {
        guard let context, let frame else { return [] }
        guard avcodec_send_packet(context, packet) >= 0 || packet == nil else { return [] }
        var output: [(CMSampleBuffer, TimeInterval)] = []
        while avcodec_receive_frame(context, frame) >= 0 {
            defer { av_frame_unref(frame) }
            if let converted = convert(frame, from: from, delay: delay) { output.append(converted) }
        }
        return output
    }

    private func convert(_ frame: UnsafeMutablePointer<AVFrame>, from: TimeInterval?, delay: TimeInterval) -> (CMSampleBuffer, TimeInterval)? {
        let rate = frame.pointee.sample_rate
        var layout = frame.pointee.ch_layout
        let channels = layout.nb_channels
        guard rate > 0, channels > 0, frame.pointee.nb_samples > 0 else { return nil }
        if layout.order != AV_CHANNEL_ORDER_NATIVE {
            av_channel_layout_default(&layout, channels)
        }
        let mask = layout.order == AV_CHANNEL_ORDER_NATIVE ? layout.u.mask : 0
        guard prepare(rate: rate, layout: &layout, mask: mask, frame: frame) else { return nil }

        var start = FFmpeg.seconds(frame.pointee.best_effort_timestamp, timeBase).map { $0 - startTime } ?? nextTime ?? 0
        let frameCount = Int(frame.pointee.nb_samples)
        nextTime = start + Double(frameCount) / Double(rate)

        // Convert (resampling is not needed: same rate, same layout, float interleaved out).
        var samples = [Float](repeating: 0, count: frameCount * Int(channels))
        guard let planes = frame.pointee.extended_data else { return nil }
        let converted: Int32 = samples.withUnsafeMutableBytes { buffer in
            // Interleaved output: one plane.
            var output: UnsafeMutablePointer<UInt8>? = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return planes.withMemoryRebound(to: UnsafePointer<UInt8>?.self, capacity: Int(channels)) { input in
                swr_convert(resampler, &output, Int32(frameCount), input, Int32(frameCount))
            }
        }
        guard converted > 0 else { return nil }
        var count = Int(converted)

        // Trim what lies before `from` (the seek target).
        var skip = 0
        if let from, start < from {
            skip = min(count, Int(((from - start) * Double(rate)).rounded()))
            start += Double(skip) / Double(rate)
            count -= skip
        }
        guard count > 0 else { return nil }

        let byteCount = count * Int(channels) * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blockBuffer) == noErr,
              let blockBuffer,
              samples.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress! + skip * Int(channels) * MemoryLayout<Float>.size,
                                                                     blockBuffer: blockBuffer, offsetIntoDestination: 0,
                                                                     dataLength: byteCount) }) == noErr
        else { return nil }

        let presentation = CMTime(seconds: start + delay, preferredTimescale: rate)
        var sampleBuffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: blockBuffer, formatDescription: formatDescription!,
                                                                   sampleCount: count, presentationTimeStamp: presentation,
                                                                   packetDescriptions: nil, sampleBufferOut: &sampleBuffer) == noErr,
              let sampleBuffer else { return nil }
        return (sampleBuffer, start + delay + Double(count) / Double(rate))
    }

    /// (Re)creates the converter and format description when the stream's format changes.
    private func prepare(rate: Int32, layout: inout AVChannelLayout, mask: UInt64, frame: UnsafeMutablePointer<AVFrame>) -> Bool {
        let channels = layout.nb_channels
        if let key = formatKey, key.rate == rate, key.channels == channels, key.mask == mask, resampler != nil { return true }
        swr_free(&resampler)
        var input = frame.pointee.ch_layout
        if input.order != AV_CHANNEL_ORDER_NATIVE { av_channel_layout_default(&input, channels) }
        guard swr_alloc_set_opts2(&resampler, &layout, AV_SAMPLE_FMT_FLT, rate, &input,
                                  AVSampleFormat(rawValue: frame.pointee.format), rate, 0, nil) >= 0,
              swr_init(resampler) >= 0 else { return false }

        var description = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels) * 4, mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels) * 4,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var channelLayout = Self.channelLayout(channels: channels, mask: mask)
        var formatDescription: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: MemoryLayout<AudioChannelLayout>.size,
                                             layout: &channelLayout, magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                             formatDescriptionOut: &formatDescription) == noErr else { return false }
        self.formatDescription = formatDescription
        formatKey = (rate, channels, mask)
        return true
    }

    /// FFmpeg's native channel mask uses the same bit order as Core Audio's channel bitmap for the
    /// first 18 channels (front left/right/centre, LFE, back, side, top…), so it maps directly.
    static func channelLayout(channels: Int32, mask: UInt64) -> AudioChannelLayout {
        var layout = AudioChannelLayout()
        if mask != 0, mask < 1 << 18, mask.nonzeroBitCount == Int(channels) {
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
            layout.mChannelBitmap = AudioChannelBitmap(rawValue: UInt32(mask))
        } else {
            switch channels {
            case 1: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
            case 2: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            default: layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
            }
        }
        return layout
    }
}
