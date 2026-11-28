import CoreGraphics
import Foundation
import Libavcodec
import Libavutil

/// Decodes picture-based subtitles (Blu-ray PGS, DVD VobSub, DVB) to images placed on the
/// subtitle canvas, for the app to draw over the video like text cues.
///
/// PGS events usually have no end: a display set stays up until the next one (often an empty
/// "clear" set). So each event also ends the stream's previous cue (`SubtitleCueStore.close`).
final class BitmapSubtitleDecoder {
    static let codecs: Set<AVCodecID> = [AV_CODEC_ID_HDMV_PGS_SUBTITLE, AV_CODEC_ID_DVD_SUBTITLE, AV_CODEC_ID_DVB_SUBTITLE]
    /// How long a cue without an end stays up if nothing ends it.
    static let openEndedLimit: TimeInterval = 30

    enum Event {
        /// A new picture from `cue.start`. Whatever this stream showed before ends there.
        case show(SubtitleCue)
        /// Nothing shown from this time (an empty display set).
        case clear(at: TimeInterval)
    }

    private var context: UnsafeMutablePointer<AVCodecContext>?
    private let timeBase: AVRational
    private let startTime: TimeInterval
    /// Fallback canvas: the video's size (DVB without a display definition, odd files).
    private let videoSize: CGSize?

    init?(parameters: UnsafePointer<AVCodecParameters>, timeBase: AVRational, startTime: TimeInterval, videoSize: CGSize?) {
        guard Self.codecs.contains(parameters.pointee.codec_id), let codec = avcodec_find_decoder(parameters.pointee.codec_id) else {
            return nil
        }
        self.timeBase = timeBase
        self.startTime = startTime
        self.videoSize = videoSize
        context = avcodec_alloc_context3(codec)
        guard let context, avcodec_parameters_to_context(context, parameters) >= 0 else { return nil }
        context.pointee.pkt_timebase = timeBase
        guard avcodec_open2(context, codec, nil) >= 0 else { return nil }
    }

    deinit { avcodec_free_context(&context) }

    func flush() {
        if let context { avcodec_flush_buffers(context) }
    }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>) -> Event? {
        guard let context, let packetStart = FFmpeg.seconds(packet.pointee.pts, timeBase) else { return nil }
        var subtitle = AVSubtitle()
        var got: Int32 = 0
        guard avcodec_decode_subtitle2(context, &subtitle, &got, packet) >= 0, got != 0 else { return nil }
        defer { avsubtitle_free(&subtitle) }

        let start = packetStart - startTime + Double(subtitle.start_display_time) / 1000
        let rects = (0..<Int(subtitle.num_rects)).compactMap { subtitle.rects[$0]?.pointee }.filter { $0.type == SUBTITLE_BITMAP }
        guard !rects.isEmpty else { return .clear(at: start) }
        // Pictures with nowhere to place them are skipped, not taken for a clear (which would end
        // the cue on screen early).
        guard let canvas = canvasSize(context) else { return nil }
        var images: [SubtitleImage] = []
        for rect in rects {
            guard let (image, hash) = Self.image(rect) else { continue }   // Fully transparent: nothing to show.
            let frame = CGRect(x: CGFloat(rect.x) / canvas.width, y: CGFloat(rect.y) / canvas.height,
                               width: CGFloat(rect.w) / canvas.width, height: CGFloat(rect.h) / canvas.height)
            images.append(SubtitleImage(image: image, frame: frame, isForced: rect.flags & AV_SUBTITLE_FLAG_FORCED != 0,
                                        contentHash: hash))
        }
        guard !images.isEmpty else { return .clear(at: start) }

        var end = start + Self.openEndedLimit
        if subtitle.end_display_time != UInt32.max, subtitle.end_display_time > subtitle.start_display_time {
            end = packetStart - startTime + Double(subtitle.end_display_time) / 1000
        } else if let duration = FFmpeg.seconds(packet.pointee.duration, timeBase), duration > 0,
                  context.pointee.codec_id != AV_CODEC_ID_HDMV_PGS_SUBTITLE {
            end = packetStart - startTime + duration
        }
        return .show(SubtitleCue(start: start, end: max(end, start + 0.05), text: SubtitleText(images: images)))
    }

    /// The area the rectangles are placed in: the decoder's (PGS presentation size, VobSub's `size:`,
    /// DVB's display definition), else the video's.
    private func canvasSize(_ context: UnsafeMutablePointer<AVCodecContext>) -> CGSize? {
        if context.pointee.width > 0, context.pointee.height > 0 {
            return CGSize(width: Int(context.pointee.width), height: Int(context.pointee.height))
        }
        if context.pointee.codec_id == AV_CODEC_ID_DVB_SUBTITLE { return CGSize(width: 720, height: 576) }
        return videoSize
    }

    /// A palettized rectangle as a premultiplied BGRA image, with a hash of its pixels (FNV-1a).
    /// The palette is 32-bit ARGB in native byte order. Nil: nothing visible.
    static func image(_ rect: AVSubtitleRect) -> (image: CGImage, hash: UInt64)? {
        let width = Int(rect.w), height = Int(rect.h), colors = Int(rect.nb_colors)
        guard width > 0, height > 0, width <= 8192, height <= 8192, colors > 0, colors <= 256,
              let indices = rect.data.0, let paletteData = rect.data.1 else { return nil }
        let stride = Int(rect.linesize.0)
        guard stride >= width else { return nil }

        var palette = [UInt32](repeating: 0, count: 256)
        paletteData.withMemoryRebound(to: UInt32.self, capacity: colors) { source in
            for index in 0..<colors {
                let argb = source[index]
                let alpha = argb >> 24
                let red = (argb >> 16 & 0xFF) * alpha / 255
                let green = (argb >> 8 & 0xFF) * alpha / 255
                let blue = (argb & 0xFF) * alpha / 255
                palette[index] = alpha << 24 | red << 16 | green << 8 | blue
            }
        }
        var pixels = [UInt32](repeating: 0, count: width * height)
        var visible = false
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for row in 0..<height {
            let line = indices + row * stride
            for column in 0..<width {
                let value = palette[Int(line[column])]
                pixels[row * width + column] = value
                if value != 0 { visible = true }
                hash = (hash ^ UInt64(value)) &* 0x0000_0100_0000_01B3
            }
        }
        guard visible else { return nil }
        let data = pixels.withUnsafeBytes { Data($0) } as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        return image.map { ($0, hash) }
    }
}
