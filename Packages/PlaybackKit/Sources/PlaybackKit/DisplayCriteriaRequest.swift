#if os(tvOS)
import AVFoundation
import CoreMedia
import MediaCore
import PlaybackPlanner

/// A TV mode worked out before playback (`PlaybackSession.expectedDisplayMode`): the planner's
/// criteria, to compare plans by, and the request made from them.
public struct ExpectedDisplayMode {
    public let display: DisplayCriteria
    public let criteria: AVDisplayCriteria
}

/// The plan's display criteria (frame rate, dynamic range) as `AVDisplayCriteria`, for the tvOS app
/// to set on its window's `AVDisplayManager` while a video plays (and clear afterwards). tvOS applies
/// only what the user's "Match Content" settings allow, so the request can always be complete.
enum DisplayCriteriaRequest {
    /// - Parameters:
    ///   - criteria: the plan's; nil: leave the display alone.
    ///   - format: what the engine hands the system (the native engine's, with Dolby Vision
    ///     signalling when it outputs Dolby Vision). Nil: a stand-in with the plan's signal.
    ///   - frameRate: what the engine shows (nil: unknown): the file's own frame rate, or what the
    ///     picture steps give out (an interpolator raises it). It wins over the plan's, which comes
    ///     from the server's metadata (the confirmed facts win, as for the plan itself).
    static func make(_ criteria: DisplayCriteria?, format: CMFormatDescription?, frameRate: Double?) -> AVDisplayCriteria? {
        guard let criteria else { return nil }
        let known = frameRate.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        let rate = criteria.matchesFrameRate ? (known ?? criteria.frameRate ?? 0) : 0
        guard rate > 0 || criteria.signal != nil else { return nil }
        let description = format ?? standIn(for: criteria.signal ?? .sdr)
        guard let description else { return nil }
        return AVDisplayCriteria(refreshRate: Float(rate), formatDescription: description)
    }

    /// The mode the original file would ask for, without opening it: for a title that starts on the
    /// server's conversion, so the TV is in the original's mode from the start and stays there when
    /// the quality goes up (`DisplayModeHold`). From the original's plan and the server's stream
    /// facts; Dolby Vision gets a `dvh1` stand-in with the file's profile and level.
    static func original(_ plan: PlaybackPlan, stream: MediaStream?) -> AVDisplayCriteria? {
        guard let criteria = plan.display else { return nil }
        let frameRate = stream?.frameRate.flatMap { $0 > 0 ? $0 : nil }
        guard criteria.signal == .dolbyVision, let video = plan.video else {
            return make(criteria, format: nil, frameRate: frameRate)
        }
        let profile: UInt8
        let compatibility: UInt8
        switch video.dolbyVision {
        case .native(let native):
            profile = UInt8(clamping: native)
            compatibility = UInt8(clamping: stream?.dolbyVision?.baseLayerCompatibility ?? (native == 5 ? 0 : 1))
        case .convertToProfile8:
            (profile, compatibility) = (8, 1)
        case .none, .baseLayer, .mpvToneMapped:
            return make(criteria, format: nil, frameRate: frameRate)
        }
        let configuration = VideoFormat.DolbyVisionConfiguration(
            versionMajor: 1, versionMinor: 0, profile: profile, level: UInt8(clamping: stream?.dolbyVision?.level ?? 6),
            rpuPresent: true, enhancementLayerPresent: false, baseLayerPresent: true, compatibility: compatibility)
        let box = configuration.box
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_2020,
            kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [box.name: box.data],
        ]
        var description: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_DolbyVisionHEVC,
                                                    width: Int32(stream?.width ?? 3840), height: Int32(stream?.height ?? 2160),
                                                    extensions: extensions as CFDictionary, formatDescriptionOut: &description)
        return make(criteria, format: status == noErr ? description : nil, frameRate: frameRate)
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
