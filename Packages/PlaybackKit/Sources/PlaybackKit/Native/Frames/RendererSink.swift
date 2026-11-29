import AVFoundation
import CoreMedia
import Foundation

/// The last step before the video renderer: wraps each finished picture in a sample buffer, with
/// a format description made from the picture itself (so HDR and Dolby Vision attachments reach
/// the display). Used only on the video feed queue.
final class RendererSink {
    private var format: CMVideoFormatDescription?

    func sampleBuffer(_ frame: VideoFrame) -> CMSampleBuffer? {
        guard frame.presentation.isValid else { return nil }
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: frame.pixels) {
            var made: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame.pixels, formatDescriptionOut: &made) == noErr
            else { return nil }
            format = made
        }
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: frame.duration, presentationTimeStamp: frame.presentation, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.pixels, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }
}
