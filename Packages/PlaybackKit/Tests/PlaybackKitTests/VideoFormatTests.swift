import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Testing
import VideoToolbox
@testable import PlaybackKit

/// The format descriptions and sample buffers the native engine builds, checked by decoding them
/// with VideoToolbox directly: the decoded frames must carry the stream's real colour signalling.
@Suite struct VideoFormatTests {
    /// Opens `file`, builds its VideoFormat and decodes the first frame.
    static func decodeFirstFrame(_ file: String, plan: VideoPlan? = nil, configuration: Data? = nil) throws -> (format: VideoFormat, frame: CVPixelBuffer) {
        let demuxer = Demuxer(interrupt: InterruptFlag())
        try demuxer.open(url: Fixtures.media(file), headers: [:], timeout: 10)
        let stream = try #require(demuxer.streams.first { $0.kind == .video })
        let parameters = try #require(demuxer.parameters(of: stream.index))
        let rate = demuxer.context!.pointee.streams[Int(stream.index)]!.pointee.avg_frame_rate
        let format = try VideoFormat.make(parameters: parameters, frameRate: rate, plan: plan, configuration: configuration)

        var session: VTDecompressionSession?
        let attributes = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange] as CFDictionary
        try #require(VTDecompressionSessionCreate(allocator: nil, formatDescription: format.description, decoderSpecification: nil,
                                                  imageBufferAttributes: attributes, outputCallback: nil,
                                                  decompressionSessionOut: &session) == noErr)
        defer { if let session { VTDecompressionSessionInvalidate(session) } }

        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        var decoded: CVPixelBuffer?
        var failedRPUs = 0
        while decoded == nil, try demuxer.read(into: packet!) {
            defer { av_packet_unref(packet) }
            guard packet!.pointee.stream_index == stream.index,
                  let sample = format.sampleBuffer(packet!, timeBase: stream.timeBase, startTime: demuxer.startTime, displayFrom: nil,
                                                   failedRPUs: &failedRPUs)
            else { continue }
            var result: CVPixelBuffer?
            var status: OSStatus = noErr
            VTDecompressionSessionDecodeFrame(session!, sampleBuffer: sample.buffer, flags: [], infoFlagsOut: nil) { decodeStatus, _, image, _, _ in
                status = decodeStatus
                result = image
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session!)
            try #require(status == noErr, "decode failed: \(status)")
            decoded = result
        }
        return (format, try #require(decoded))
    }

    @Test func hdr10FramesArePQAndBT2020() throws {
        let (_, frame) = try Self.decodeFirstFrame("hevc_hdr10.mkv")
        func attachment(_ key: CFString) -> String? { CVBufferCopyAttachment(frame, key, nil) as? String }
        #expect(attachment(kCVImageBufferTransferFunctionKey) == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(attachment(kCVImageBufferColorPrimariesKey) == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(attachment(kCVImageBufferYCbCrMatrixKey) == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        #expect(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    @Test func sdrFramesAreBT709OrUntagged() throws {
        let (_, frame) = try Self.decodeFirstFrame("hevc_hvc1.mp4")
        let transfer = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
        #expect(transfer != kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    @Test(arguments: ["audio_flac.mkv", "h264_aac.mp4", "hevc_hvc1.mp4"])
    func decodesFirstFrame(_ file: String) throws {
        let (_, frame) = try Self.decodeFirstFrame(file)
        #expect(CVPixelBufferGetWidth(frame) == 1280)
    }

    /// A record rebuilt from the stream's own parameter sets (the in-band case) decodes the same.
    @Test func rebuiltRecordDecodes() throws {
        let demuxer = Demuxer(interrupt: InterruptFlag())
        try demuxer.open(url: Fixtures.media("hevc_hdr10.mkv"), headers: [:], timeout: 10)
        let stream = try #require(demuxer.streams.first { $0.kind == .video })
        let parameters = try #require(demuxer.parameters(of: stream.index))
        let original = Data(bytes: parameters.pointee.extradata, count: Int(parameters.pointee.extradata_size))
        let units = try #require(HEVCParameterSets.units(inConfiguration: original))
        var header = original.prefix(23)
        header[header.startIndex + 22] = 0
        let rebuilt = try #require(HEVCParameterSets.configuration(header: Data(header), units: units))

        #expect(throws: VideoFormat.FormatError.missingParameterSets) {
            try VideoFormat.make(parameters: parameters, frameRate: AVRational(num: 24, den: 1), plan: nil, configuration: Data(header))
        }
        let (_, frame) = try Self.decodeFirstFrame("hevc_hdr10.mkv", configuration: rebuilt)
        #expect(CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
                == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    /// An unknown average frame rate is reported as unknown (for display criteria), while packets
    /// without a duration still get 24 fps.
    @Test func unknownFrameRateStaysUnknown() throws {
        let demuxer = Demuxer(interrupt: InterruptFlag())
        try demuxer.open(url: Fixtures.media("hevc_hdr10.mkv"), headers: [:], timeout: 10)
        let stream = try #require(demuxer.streams.first { $0.kind == .video })
        let parameters = try #require(demuxer.parameters(of: stream.index))
        let unknown = try VideoFormat.make(parameters: parameters, frameRate: AVRational(num: 0, den: 0), plan: nil)
        #expect(unknown.frameRate == nil)
        #expect(unknown.frameDuration == CMTime(value: 1, timescale: 24))
        let known = try VideoFormat.make(parameters: parameters, frameRate: AVRational(num: 60000, den: 1001), plan: nil)
        #expect(abs((known.frameRate ?? 0) - 59.94) < 0.01)
    }

    @Test func mpvPlansAreRefused() throws {
        #expect(throws: VideoFormat.FormatError.self) {
            try Self.decodeFirstFrame("hevc_hdr10.mkv", plan: VideoPlan(streamID: "v", dolbyVision: .mpvToneMapped, output: .hdr10))
        }
    }

    /// A conversion plan for a file without a profile 7 configuration plays it as plain HEVC.
    /// (Real profile 7 conversion: `DolbyVisionRPUTests` and the live `NativePlaybackIntegrationTests`.)
    @Test func conversionNeedsAProfile7Configuration() throws {
        let (format, frame) = try Self.decodeFirstFrame("hevc_hdr10.mkv", plan: VideoPlan(streamID: "v", dolbyVision: .convertToProfile8, output: .dolbyVision))
        #expect(!format.isDolbyVision && !format.convertsProfile7)
        #expect(format.dolbyVisionLoss != nil)
        #expect(CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
                == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }
}
