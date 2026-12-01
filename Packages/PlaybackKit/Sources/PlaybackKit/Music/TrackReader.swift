import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import MediaCore

/// One song file, opened and decoded to PCM sample buffers (`AudioDecoder`: lossless, every
/// channel, the file's own rate). FFmpeg drops the encoder's delay and padding itself (MP3 LAME/
/// Xing headers, AAC edit lists, Opus pre-skip), so what comes out is exactly the song's samples:
/// the basis of gapless playback. Network files are read through a `ReadAheadCache`.
/// Not thread-safe: used on the music feed's queue (or the open queue, before it is handed over).
final class TrackReader {
    let track: MusicTrack
    let format: MusicFormat
    /// The file's duration, else the backend's.
    let duration: TimeInterval?
    let interrupt: InterruptFlag
    private let demuxer: Demuxer
    private let decoder: AudioDecoder
    private let streamIndex: Int32
    private let cache: ReadAheadCache?
    private var packet: UnsafeMutablePointer<AVPacket>?
    private var finished = false

    /// The cache's URLSession setup (tests serve files through a URLProtocol).
    nonisolated(unsafe) static var cacheConfiguration: @Sendable () -> URLSessionConfiguration = { .default }

    /// Opens the file and its first audio stream. Throws `PlaybackError`.
    /// - Parameters:
    ///   - stopping: stopping it stops this reader too (all of one playback's readers); `close`
    ///     stops only this one.
    ///   - holdingDownload: download only what opening the file needs (and what is read), not the
    ///     rest, until `holdDownload(false)`: a next track waiting for the current one's download.
    init(track: MusicTrack, stopping parent: InterruptFlag? = nil, holdingDownload: Bool = false) throws {
        self.track = track
        let interrupt = InterruptFlag(parent: parent)
        self.interrupt = interrupt
        demuxer = Demuxer(interrupt: interrupt)
        // Songs are small: a modest disk window still holds most files whole.
        cache = track.url.isFileURL ? nil
            : try? ReadAheadCache(url: track.url, headers: track.headers, capacity: 96 << 20,
                                  configuration: Self.cacheConfiguration(), heldLead: 2 << 20)
        if holdingDownload { cache?.setHeld(true) }
        do {
            try demuxer.open(url: track.url, headers: track.headers, timeout: 15, cache: cache)
        } catch {
            cache?.close()
            throw error
        }
        guard let stream = demuxer.streams.first(where: { $0.kind == .audio && !$0.isAttachedPicture }),
              let parameters = demuxer.parameters(of: stream.index) else {
            demuxer.close()
            cache?.close()
            throw PlaybackError.unsupported("no audio in the file")
        }
        streamIndex = stream.index
        do {
            decoder = try AudioDecoder(parameters: parameters, timeBase: stream.timeBase, startTime: demuxer.startTime)
        } catch {
            demuxer.close()
            cache?.close()
            throw error
        }
        let bits = Int(parameters.pointee.bits_per_raw_sample)
        let codec = stream.codecName
        format = MusicFormat(codec: codec, sampleRate: Int(parameters.pointee.sample_rate),
                             bitDepth: bits > 0 ? bits : codec.hasPrefix("pcm") ? Int(parameters.pointee.bits_per_coded_sample) : nil,
                             channels: Int(parameters.pointee.ch_layout.nb_channels))
        duration = demuxer.duration ?? track.duration
        packet = av_packet_alloc()
    }

    deinit {
        av_packet_free(&packet)
        close()
    }

    /// Positions the file for reading from `time` (decode with `from: time` to drop what's before it).
    func seek(to time: TimeInterval) throws {
        guard time > 0 else { return }
        try demuxer.seek(to: time, keyframesOf: streamIndex)
        decoder.flush()
    }

    /// The next decoded buffers, in order; nil once the whole file has been returned.
    /// - Parameter from: samples before this time in the file are dropped (after a seek).
    func read(from: TimeInterval?) throws -> [CMSampleBuffer]? {
        guard !finished, let packet else { return nil }
        while true {
            guard try demuxer.read(into: packet) else {
                finished = true
                // The decoder's last frames, and what it gathered into the last short buffer.
                let tail = decoder.decode(nil, from: from, delay: 0).map(\.buffer)
                return tail.isEmpty ? nil : tail
            }
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == streamIndex else { continue }
            let buffers = decoder.decode(packet, from: from, delay: 0)
            if !buffers.isEmpty { return buffers.map(\.buffer) }
        }
    }

    // MARK: Download (thread-safe)

    /// Holds or resumes downloading the rest of the file.
    func holdDownload(_ held: Bool) {
        cache?.setHeld(held)
    }

    /// The whole file is here (or it is a local file).
    var isDownloaded: Bool { cache?.reachedEnd ?? true }

    /// Playing on from here won't catch up with the download (`ReadAheadCache.keepsUp`).
    var downloadKeepsUp: Bool { cache?.keepsUp(duration: duration, margin: Self.keepUpMargin) ?? true }

    /// Seconds of spare time the download must have over playback.
    static let keepUpMargin: TimeInterval = 3

    func close() {
        interrupt.stop()
        demuxer.close()
        cache?.close()
    }
}
