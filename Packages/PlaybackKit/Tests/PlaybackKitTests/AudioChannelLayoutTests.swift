import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import PlaybackKit

/// Decoded PCM reaches `AVSampleBufferAudioRenderer` complete and correctly labelled: every channel,
/// in order, at the file's rate, bit-exact, with Core Audio speaker labels for every position FFmpeg
/// names (TrueHD 7.1 played silently when FFmpeg's mask went over as a Core Audio bitmap).
struct AudioChannelLayoutTests {
    private func decoded(_ data: Data) -> (tag: AudioChannelLayoutTag, labels: [AudioChannelLabel]) {
        data.withUnsafeBytes { raw in
            let layout = raw.baseAddress!.assumingMemoryBound(to: AudioChannelLayout.self).pointee
            let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
            let descriptions = (raw.baseAddress! + offset).assumingMemoryBound(to: AudioChannelDescription.self)
            return (layout.mChannelLayoutTag, (0..<Int(layout.mNumberChannelDescriptions)).map { descriptions[$0].mChannelLabel })
        }
    }

    private func labels(mask: UInt64) -> [AudioChannelLabel] {
        var layout = AVChannelLayout()
        av_channel_layout_from_mask(&layout, mask)
        return decoded(AudioDecoder.pcmChannelLayout(AudioDecoder.positions(of: layout))).labels
    }

    @Test func sevenOneUsesSidesAsSurroundsAndBacksAsRears() {
        // FFmpeg 7.1: FL FR FC LFE BL BR SL SR.
        #expect(labels(mask: 0x63F) == [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                                        kAudioChannelLabel_LFEScreen, kAudioChannelLabel_RearSurroundLeft,
                                        kAudioChannelLabel_RearSurroundRight, kAudioChannelLabel_LeftSurround,
                                        kAudioChannelLabel_RightSurround])
    }

    @Test func fiveOneSideAndBackBothBecomeSurrounds() {
        let surrounds: [AudioChannelLabel] = [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                                              kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]
        #expect(labels(mask: 0x60F) == surrounds)   // 5.1(side)
        #expect(labels(mask: 0x3F) == surrounds)    // 5.1 (back)
    }

    @Test func heightsWidesAndTheRestArePlacedNotDropped() {
        // 7.1.4 (FFmpeg "7.1.4"): the four heights are top front / top back pairs.
        let heights = labels(mask: 0x63F | 1 << 12 | 1 << 14 | 1 << 15 | 1 << 17)
        #expect(heights.count == 12)
        #expect(Array(heights.suffix(4)) == [kAudioChannelLabel_VerticalHeightLeft, kAudioChannelLabel_VerticalHeightRight,
                                             kAudioChannelLabel_TopBackLeft, kAudioChannelLabel_TopBackRight])
        // 22.2's extras and the matrix pair.
        #expect(labels(mask: 1 << 29 | 1 << 30) == [kAudioChannelLabel_LeftTotal, kAudioChannelLabel_RightTotal])
        #expect(labels(mask: 1 << 31 | 1 << 32 | 1 << 35 | 1 << 36 | 1 << 37 | 1 << 38)
            == [kAudioChannelLabel_LeftWide, kAudioChannelLabel_RightWide, kAudioChannelLabel_LFE2,
                kAudioChannelLabel_LeftTopMiddle, kAudioChannelLabel_RightTopMiddle, kAudioChannelLabel_CenterBottom])
    }

    @Test func customOrderKeepsTheFilesOrder() {
        var layout = AVChannelLayout()
        #expect(av_channel_layout_custom_init(&layout, 3) == 0)
        defer { av_channel_layout_uninit(&layout) }
        layout.u.map[0].id = AV_CHAN_FRONT_RIGHT
        layout.u.map[1].id = AV_CHAN_FRONT_LEFT
        layout.u.map[2].id = AVChannel(rawValue: 27)   // a position FFmpeg reserves: kept as discrete
        let result = decoded(AudioDecoder.pcmChannelLayout(AudioDecoder.positions(of: layout)))
        #expect(result.tag == kAudioChannelLayoutTag_UseChannelDescriptions)
        #expect(result.labels == [kAudioChannelLabel_Right, kAudioChannelLabel_Left, kAudioChannelLabel_Discrete_0])
    }

    @Test func unspecifiedAndAmbisonicLayouts() {
        var unspecified = AVChannelLayout()
        unspecified.order = AV_CHANNEL_ORDER_UNSPEC
        unspecified.nb_channels = 6
        #expect(decoded(AudioDecoder.pcmChannelLayout(AudioDecoder.positions(of: unspecified))).labels.count == 6)

        var ambisonic = AVChannelLayout()
        ambisonic.order = AV_CHANNEL_ORDER_AMBISONIC
        ambisonic.nb_channels = 4
        #expect(decoded(AudioDecoder.pcmChannelLayout(AudioDecoder.positions(of: ambisonic))).labels
            == (0..<4).map { kAudioChannelLabel_HOA_SN3D | UInt32($0) })
    }

    @Test func stereoAndMonoUseTags() {
        #expect(decoded(AudioDecoder.pcmChannelLayout([AV_CHAN_FRONT_LEFT, AV_CHAN_FRONT_RIGHT])).tag == kAudioChannelLayoutTag_Stereo)
        #expect(decoded(AudioDecoder.pcmChannelLayout([AV_CHAN_FRONT_CENTER])).tag == kAudioChannelLayoutTag_Mono)
    }

    /// 7.1 FLAC, 96 kHz, 24-bit, channel n a (n+1)×250 Hz tone: through the decoder every channel
    /// arrives in order, at 96 kHz, on the 24-bit grid (no dither, resampling or remixing).
    @Test func hiResSevenOneDecodesBitExactInOrder() throws {
        let demuxer = Demuxer(interrupt: InterruptFlag())
        try demuxer.open(url: Fixtures.media("audio_flac_7_1_96k.mkv"), headers: [:], timeout: 5)
        defer { demuxer.close() }
        let stream = try #require(demuxer.streams.first { $0.kind == .audio })
        let decoder = try AudioDecoder(parameters: try #require(demuxer.parameters(of: stream.index)), timeBase: stream.timeBase,
                                       startTime: demuxer.startTime)
        var channels: [[Float]] = Array(repeating: [], count: 8)
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        var buffers: [CMSampleBuffer] = []
        while try demuxer.read(into: packet!) {
            buffers += decoder.decode(packet, from: nil, delay: 0).map(\.buffer)
            av_packet_unref(packet)
        }
        buffers += decoder.decode(nil, from: nil, delay: 0).map(\.buffer)
        let description = try #require(buffers.first.flatMap(CMSampleBufferGetFormatDescription))
        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee)
        #expect(asbd.mSampleRate == 96000)
        #expect(asbd.mChannelsPerFrame == 8)
        var size = 0
        let layout = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size))
        #expect(decoded(Data(bytes: layout, count: size)).labels.count == 8)

        for buffer in buffers {
            let block = try #require(CMSampleBufferGetDataBuffer(buffer))
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            _ = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            for (index, sample) in samples.enumerated() { channels[index % 8].append(sample) }
        }
        let duration = Double(channels[0].count) / 96000
        #expect(abs(duration - 0.5) < 0.01)
        for (index, channel) in channels.enumerated() {
            #expect(channel.allSatisfy { ($0 * 8_388_608).rounded() == $0 * 8_388_608 }, "channel \(index) off the 24-bit grid")
            #expect((channel.max() ?? 0) > 0.49, "channel \(index) lost level")
            // Zero crossings give the tone, so the channel order is the file's.
            let crossings = zip(channel, channel.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
            let frequency = Double(crossings) / 2 / duration
            #expect(abs(frequency - Double((index + 1) * 250)) < 10, "channel \(index) carries \(frequency) Hz")
        }
    }
}
