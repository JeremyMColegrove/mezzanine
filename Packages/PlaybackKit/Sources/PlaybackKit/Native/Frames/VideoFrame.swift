import CoreMedia
import CoreVideo
import Foundation

/// One decoded picture on its way to the display. Its colour, HDR and Dolby Vision metadata travel
/// as attachments of `pixels`; a stage that makes a new picture keeps them (`replacingPixels`).
struct VideoFrame: @unchecked Sendable {   // Pixel buffers are handed on, never changed in place.
    let pixels: CVPixelBuffer
    let presentation: CMTime
    let duration: CMTime

    var start: TimeInterval { presentation.seconds }
    var end: TimeInterval { start + (duration.isValid ? duration.seconds : 0) }

    /// The same moment with a new picture (a filter's output), with this picture's metadata.
    func replacingPixels(_ newPixels: CVPixelBuffer) -> VideoFrame {
        CVBufferPropagateAttachments(pixels, newPixels)
        return VideoFrame(pixels: newPixels, presentation: presentation, duration: duration)
    }
}

/// What a stage takes in and gives out: the picture's size and timing. Pixel formats are the
/// stage's own business (decoders pick 8-bit for SDR and 10-bit for HDR).
struct FrameFormat: Sendable, Equatable {
    var width: Int
    var height: Int
    /// Frames per second, when the stream says.
    var frameRate: Double?
    /// `kCVImageBufferTransferFunctionKey`'s value (PQ, HLG, BT.709…), when known.
    var transferFunction: String?
    var isDolbyVision: Bool

    init(width: Int, height: Int, frameRate: Double? = nil, transferFunction: String? = nil, isDolbyVision: Bool = false) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.transferFunction = transferFunction
        self.isDolbyVision = isDolbyVision
    }

    /// The decoder's output for a video track.
    init(_ description: CMVideoFormatDescription, frameRate: Double?, isDolbyVision: Bool) {
        let dimensions = CMVideoFormatDescriptionGetDimensions(description)
        let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
        self.init(width: Int(dimensions.width), height: Int(dimensions.height), frameRate: frameRate,
                  transferFunction: transfer as? String, isDolbyVision: isDolbyVision)
    }
}
