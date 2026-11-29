import CoreGraphics
import Foundation
import Libavcodec
import Libavformat

/// The file's subtitle streams, decoded on the demux thread as their packets are read: text
/// (SRT, WebVTT, mov_text…) and bitmaps (PGS, VobSub, DVB) into `cues`; styled ASS/SSA into libass
/// (`ass`). Used only on the demux thread; `cues` and `ass` are read from the main actor.
final class SubtitleSinks {
    private let cues: SubtitleCueStore
    private let ass: ASSSubtitles
    private let startTime: TimeInterval
    private var text: [Int32: TextSubtitleDecoder] = [:]
    private var bitmaps: [Int32: BitmapSubtitleDecoder] = [:]
    private var styled: [Int32: Demuxer.Stream] = [:]

    /// - Parameter styledASS: ASS goes to libass only where the app draws its pictures; elsewhere
    ///   it's decoded as plain text.
    init(demuxer: Demuxer, styledASS: Bool, videoSize: CGSize?, cues: SubtitleCueStore, ass: ASSSubtitles) {
        self.cues = cues
        self.ass = ass
        startTime = demuxer.startTime
        let styledStreams = styledASS
            ? demuxer.streams.filter { $0.kind == .subtitle && [AV_CODEC_ID_ASS, AV_CODEC_ID_SSA].contains($0.codecID) }
            : []
        // Attached fonts are copied into libass: only for files that have styled subtitles.
        ass.prepare(fonts: styledStreams.isEmpty ? [] : demuxer.fontAttachments(), videoSize: videoSize)
        for stream in demuxer.streams where stream.kind == .subtitle {
            guard let parameters = demuxer.parameters(of: stream.index) else { continue }
            if styledStreams.contains(where: { $0.index == stream.index }) {
                ass.addEmbedded(stream.index, header: demuxer.extradata(of: stream.index))
                styled[stream.index] = stream
            } else if let decoder = TextSubtitleDecoder(parameters: parameters, timeBase: stream.timeBase, startTime: startTime) {
                text[stream.index] = decoder
            } else if let decoder = BitmapSubtitleDecoder(parameters: parameters, timeBase: stream.timeBase,
                                                          startTime: startTime, videoSize: videoSize) {
                bitmaps[stream.index] = decoder
            }
        }
    }

    /// Decodes `packet` if it belongs to a subtitle stream.
    func consume(_ packet: UnsafeMutablePointer<AVPacket>) {
        let index = packet.pointee.stream_index
        if let stream = styled[index] {
            if let data = packet.pointee.data, let start = FFmpeg.seconds(packet.pointee.pts, stream.timeBase) {
                let duration = FFmpeg.seconds(packet.pointee.duration, stream.timeBase) ?? 0
                ass.process(index, data: data, size: Int(packet.pointee.size), start: start - startTime, duration: duration)
            }
        } else if let decoder = text[index] {
            if let cue = decoder.decode(packet) { cues.insert(cue, stream: index) }
        } else if let decoder = bitmaps[index], let event = decoder.decode(packet) {
            switch event {
            case let .show(cue):
                cues.close(stream: index, at: cue.start)
                cues.insert(cue, stream: index)
            case let .clear(time):
                cues.close(stream: index, at: time)
            }
        }
    }

    /// After a seek: nothing half-decoded carries over.
    func flush() {
        text.values.forEach { $0.flush() }
        flushBitmaps()
    }

    /// After an audio resync's jump back: a display set cut by the jump must not merge with the next.
    func flushBitmaps() {
        bitmaps.values.forEach { $0.flush() }
    }
}
