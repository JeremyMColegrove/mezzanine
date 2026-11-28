import CoreMedia
import CoreVideo
import Foundation
import os
import MediaCore
import VideoToolbox

/// Decodes the video with VideoToolbox, so the renderer is given finished frames.
///
/// The renderer could decode the compressed samples itself, but its own decoding is paced lazily:
/// while nothing else on screen redraws it misses about one frame in every 200 ms (dropped before
/// display, with every sample on time), on any frame rate. Decoded frames are shown on time
/// (docs/decisions.md, 2026-11-28). This is also how Safari and other players feed the layer.
///
/// Frames come out of the decoder in decode order; they're handed on in presentation order. A
/// frame is released once a later decode timestamp has been fed (nothing earlier can follow, since
/// a frame's decode time never exceeds its presentation time). Used only on the video feed queue.
final class VideoDecoder {
    struct Frame {
        let buffer: CMSampleBuffer
        let start: TimeInterval
        let end: TimeInterval
    }

    enum DecodeError: Error, CustomStringConvertible {
        case cannotCreate(OSStatus)
        var description: String {
            switch self {
            case let .cannotCreate(status): "the video decoder can't be created (\(status))"
            }
        }
    }

    /// Frames held for reordering, in presentation order. Streams without decode timestamps fall
    /// back to holding this many.
    static let fallbackReorderDepth = 8
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Native")

    private var session: VTDecompressionSession?
    private var sessionFormat: CMFormatDescription?
    private var outputFormat: CMVideoFormatDescription?
    /// Decoded, not yet released, sorted by start.
    private var held: [Frame] = []
    /// The highest decode time fed since the last flush.
    private var fedDecodeTime: CMTime = .negativeInfinity
    /// After the session was lost, frames are skipped until the next keyframe.
    private var waitingForKeyframe = false
    /// Frames the decoder refused (corrupt data); counted for the trace.
    private(set) var failedFrames = 0

    deinit { invalidate() }

    /// Decodes one compressed sample. Returns the frames that are now ready, in presentation order.
    /// - Parameter show: false decodes it only as a reference for later frames (before a seek target).
    func decode(_ sample: CMSampleBuffer, show: Bool) throws -> [Frame] {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return [] }
        if session == nil || !CMFormatDescriptionEqual(format, otherFormatDescription: sessionFormat) {
            try makeSession(format)
        }
        let isKeyframe = Self.isKeyframe(sample)
        if waitingForKeyframe {
            guard isKeyframe else { return [] }
            waitingForKeyframe = false
        }
        guard let session else { return [] }

        let decodeTime = CMSampleBufferGetDecodeTimeStamp(sample)
        // Synchronous: the output arrives before the call returns. No real-time pacing hint: the
        // frames are wanted ahead of the clock.
        let collector = Collector()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: show ? [] : [._DoNotOutputFrame],
                                                       infoFlagsOut: nil) { status, _, imageBuffer, presentation, duration in
            collector.add(status: status, image: imageBuffer, presentation: presentation, duration: duration)
        }
        let decoded = collector.outputs.compactMap { output -> Frame? in
            guard output.status == noErr, let image = output.image else {
                if output.status != noErr { failedFrames += 1 }
                return nil
            }
            return makeFrame(image, presentation: output.presentation, duration: output.duration)
        }
        switch status {
        case noErr:
            break
        case kVTInvalidSessionErr:
            // The system took the decoder away (GPU change, app in the background): start again
            // at the next keyframe.
            Self.logger.notice("Video decoder session invalidated; restarting at the next keyframe")
            invalidate()
            waitingForKeyframe = !isKeyframe
            if isKeyframe { return try decode(sample, show: show) }
            return []
        default:
            failedFrames += 1
        }
        for frame in decoded { insert(frame) }
        if decodeTime.isValid { fedDecodeTime = max(fedDecodeTime, decodeTime) }
        return release()
    }

    /// The frames still held, at the end of the stream.
    func drain() -> [Frame] {
        defer { held.removeAll() }
        return held
    }

    /// Forgets everything in flight (a seek).
    func flush() {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        held.removeAll()
        fedDecodeTime = .negativeInfinity
    }

    func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        sessionFormat = nil
        held.removeAll()
        fedDecodeTime = .negativeInfinity
    }

    // MARK: Private

    private func makeSession(_ format: CMFormatDescription) throws {
        invalidate()
        // The decoder's own output format (8-bit for SDR, 10-bit for HDR), in IOSurfaces the
        // display can show directly.
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var specification: [CFString: Any] = [:]
        #if os(macOS)
        specification[kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder] = true
        #endif
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                                  decoderSpecification: specification as CFDictionary,
                                                  imageBufferAttributes: attributes as CFDictionary,
                                                  outputCallback: nil, decompressionSessionOut: &session)
        guard status == noErr, let session else { throw DecodeError.cannotCreate(status) }
        self.session = session
        sessionFormat = format
    }

    private func makeFrame(_ image: CVImageBuffer, presentation: CMTime, duration: CMTime) -> Frame? {
        guard presentation.isValid else { return nil }
        if outputFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(outputFormat!, imageBuffer: image) {
            var format: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr
            else { return nil }
            outputFormat = format
        }
        guard let outputFormat else { return nil }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: presentation, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: outputFormat,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        let start = presentation.seconds
        return Frame(buffer: sample, start: start, end: start + (duration.isValid ? duration.seconds : 0))
    }

    private func insert(_ frame: Frame) {
        let index = held.firstIndex { $0.start > frame.start } ?? held.endIndex
        held.insert(frame, at: index)
    }

    /// The held frames no later frame can come before.
    private func release() -> [Frame] {
        let count: Int
        if fedDecodeTime.isNumeric {
            let limit = fedDecodeTime.seconds + 0.0005
            count = held.prefix { $0.start <= limit }.count
        } else {
            count = max(0, held.count - Self.fallbackReorderDepth)
        }
        guard count > 0 else { return [] }
        defer { held.removeFirst(count) }
        return Array(held.prefix(count))
    }

    /// What the decoder's output handler hands back (it is called on the decoding thread, before
    /// the synchronous decode returns).
    private final class Collector: @unchecked Sendable {
        struct Output {
            let status: OSStatus
            let image: CVImageBuffer?
            let presentation: CMTime
            let duration: CMTime
        }
        private let lock = NSLock()
        private var stored: [Output] = []
        var outputs: [Output] { lock.withLock { stored } }

        func add(status: OSStatus, image: CVImageBuffer?, presentation: CMTime, duration: CMTime) {
            lock.withLock { stored.append(Output(status: status, image: image, presentation: presentation, duration: duration)) }
        }
    }

    private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }
}
