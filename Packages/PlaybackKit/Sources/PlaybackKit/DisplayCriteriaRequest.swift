#if os(tvOS)
import AVFoundation
import CoreMedia
import PlaybackPlanner

/// The plan's display criteria (frame rate, dynamic range) as `AVDisplayCriteria`, for the tvOS app
/// to set on its window's `AVDisplayManager` while a video plays (and clear afterwards). tvOS applies
/// only what the user's "Match Content" settings allow, so the request can always be complete.
enum DisplayCriteriaRequest {
    /// - Parameters:
    ///   - criteria: the plan's; nil: leave the display alone.
    ///   - format: what the engine hands the system (the native engine's, with Dolby Vision
    ///     signalling when it outputs Dolby Vision). Nil: a stand-in with the plan's signal.
    ///   - frameRate: the stream's frame rate (nil: unknown), used when the plan matches the frame
    ///     rate but the server didn't know it.
    static func make(_ criteria: DisplayCriteria?, format: CMFormatDescription?, frameRate: Double?) -> AVDisplayCriteria? {
        guard let criteria else { return nil }
        let rate = criteria.matchesFrameRate ? (criteria.frameRate ?? frameRate ?? 0) : 0
        guard rate > 0 || criteria.signal != nil else { return nil }
        let description = format ?? standIn(for: criteria.signal ?? .sdr)
        guard let description else { return nil }
        return AVDisplayCriteria(refreshRate: Float(rate), formatDescription: description)
    }

    /// An HEVC format description that only carries the colour of `signal` (MPV's output).
    static func standIn(for signal: VideoSignal) -> CMFormatDescription? {
        var extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_2020,
        ]
        switch signal {
        case .sdr:
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCVImageBufferColorPrimaries_ITU_R_709_2
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCVImageBufferYCbCrMatrix_ITU_R_709_2
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCVImageBufferTransferFunction_ITU_R_709_2
        case .hlg:
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCVImageBufferTransferFunction_ITU_R_2100_HLG
        case .hdr10, .hdr10Plus, .dolbyVision:
            // MPV never outputs Dolby Vision; anything HDR from a stand-in is HDR10.
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        }
        var description: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 3840, height: 2160,
                                                    extensions: extensions as CFDictionary, formatDescriptionOut: &description)
        return status == noErr ? description : nil
    }
}
#endif
