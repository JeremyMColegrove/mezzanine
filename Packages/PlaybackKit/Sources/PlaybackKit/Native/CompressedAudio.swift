import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavutil

/// Dolby Digital (AC3) and Dolby Digital Plus (EAC3, Atmos included) handed to
/// `AVSampleBufferAudioRenderer` as they are in the file. The system then bitstreams them where the
/// output takes it (HDMI to a receiver: the receiver decodes, Atmos intact) and decodes them itself
/// otherwise (speakers, headphones, spatial audio). Used only on the demux thread.
final class CompressedAudio {
    static let codecs: [AVCodecID: AudioFormatID] = [AV_CODEC_ID_AC3: kAudioFormatAC3, AV_CODEC_ID_EAC3: kAudioFormatEnhancedAC3]

    let codecName: String
    private let formatDescription: CMAudioFormatDescription
    private let timeBase: AVRational
    private let startTime: TimeInterval
    private let sampleRate: Double
    private let framesPerPacket: Int

    init(parameters: UnsafePointer<AVCodecParameters>, timeBase: AVRational, startTime: TimeInterval) throws {
        let codec = parameters.pointee.codec_id
        codecName = FFmpeg.codecName(codec)
        guard let formatID = Self.codecs[codec] else { throw PlaybackError.unsupported("\(codecName) can't be passed through") }
        let rate = parameters.pointee.sample_rate
        let channels = parameters.pointee.ch_layout.nb_channels
        guard rate > 0, channels > 0 else { throw PlaybackError.unsupported("\(codecName) without a sample rate or channels") }
        self.timeBase = timeBase
        self.startTime = startTime
        sampleRate = Double(rate)
        // AC3 and EAC3 frames carry 1536 samples (EAC3 can use fewer blocks; the timestamps decide).
        framesPerPacket = parameters.pointee.frame_size > 0 ? Int(parameters.pointee.frame_size) : 1536

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: formatID, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0, mReserved: 0)
        let layout = parameters.pointee.ch_layout
        var channelLayout = AudioDecoder.channelLayout(channels: channels, mask: layout.order == AV_CHANNEL_ORDER_NATIVE ? layout.u.mask : 0)
        var formatDescription: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: MemoryLayout<AudioChannelLayout>.size,
                                                    layout: &channelLayout, magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &formatDescription)
        guard status == noErr, let formatDescription else {
            throw PlaybackError.unsupported("\(codecName): format description refused (\(status))")
        }
        self.formatDescription = formatDescription
    }

    /// The packet as one compressed sample buffer, in playback time.
    /// - Parameters:
    ///   - from: packets ending before this time are dropped; one that starts before it is trimmed.
    ///   - delay: added to the timestamp; positive plays the audio later.
    func sampleBuffer(_ packet: UnsafePointer<AVPacket>, from: TimeInterval?, delay: TimeInterval) -> (buffer: CMSampleBuffer, end: TimeInterval)? {
        let size = Int(packet.pointee.size)
        guard size > 0, let data = packet.pointee.data,
              let start = FFmpeg.seconds(packet.pointee.pts, timeBase).map({ $0 - startTime }) else { return nil }
        let duration = FFmpeg.seconds(packet.pointee.duration, timeBase).flatMap { $0 > 0 ? $0 : nil }
            ?? Double(framesPerPacket) / sampleRate
        let end = start + duration
        if let from, end <= from { return nil }

        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: size,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blockBuffer) == noErr,
              let blockBuffer,
              CMBlockBufferReplaceDataBytes(with: data, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: size) == noErr
        else { return nil }

        var packetDescription = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
        var sampleBuffer: CMSampleBuffer?
        let presentation = CMTime(seconds: start + delay, preferredTimescale: CMTimeScale(sampleRate))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: blockBuffer, formatDescription: formatDescription,
                                                                   sampleCount: 1, presentationTimeStamp: presentation,
                                                                   packetDescriptions: &packetDescription, sampleBufferOut: &sampleBuffer) == noErr,
              let sampleBuffer else { return nil }
        // A frame straddling the seek target plays from the target only.
        if let from, start < from {
            let trim = CMTime(seconds: from - start, preferredTimescale: CMTimeScale(sampleRate))
            CMSetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart,
                            value: CMTimeCopyAsDictionary(trim, allocator: nil), attachmentMode: kCMAttachmentMode_ShouldPropagate)
        }
        return (sampleBuffer, end + delay)
    }
}
