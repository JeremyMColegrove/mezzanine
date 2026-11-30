import CoreGraphics
import Foundation
import Libavcodec
import Libavformat
import Testing
@testable import PlaybackKit

/// PGS decoded to images by the native engine. `subs_pgs.mkv` (scripts/gen_pgs.py): a 168×88 box
/// with "PGS" at (556, 572) on a 1280×720 canvas, then an empty "clear" display set. The script writes
/// 0.2–1.8 s, but muxing shifts the stream to start at 0: the file's packets are at 0 and 1.6 s.
@MainActor
@Suite(.serialized) struct BitmapSubtitleTests {
    static let file = "subs_pgs.mkv"
    static let expectedFrame = CGRect(x: 556.0 / 1280, y: 572.0 / 720, width: 168.0 / 1280, height: 88.0 / 720)

    @Test func decoderGivesAPlacedImageThenAClear() throws {
        try #require(Fixtures.exists(Self.file), "Run scripts/make-fixtures.sh first.")
        let demuxer = Demuxer(interrupt: InterruptFlag())
        try demuxer.open(url: Fixtures.media(Self.file), headers: [:], timeout: 10)
        defer { demuxer.close() }
        let stream = try #require(demuxer.streams.first { $0.kind == .subtitle })
        let parameters = try #require(demuxer.parameters(of: stream.index))
        let decoder = try #require(BitmapSubtitleDecoder(parameters: parameters, timeBase: stream.timeBase,
                                                         startTime: demuxer.startTime, videoSize: nil))
        var events: [BitmapSubtitleDecoder.Event] = []
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        while let packet, av_read_frame(demuxer.context, packet) >= 0 {
            defer { av_packet_unref(packet) }
            if packet.pointee.stream_index == stream.index, let event = decoder.decode(packet) { events.append(event) }
        }
        try #require(events.count == 2)
        guard case let .show(cue) = events[0], case let .clear(at: clearTime) = events[1] else {
            Issue.record("expected show then clear, got \(events)")
            return
        }
        #expect(abs(cue.start - 0) < 0.01)
        #expect(cue.end > 1.6, "open-ended until something ends it")
        #expect(abs(clearTime - 1.6) < 0.01)
        let image = try #require(cue.text.images.first)
        #expect(cue.text.images.count == 1)
        #expect(image.image.width == 168 && image.image.height == 88)
        #expect(abs(image.frame.minX - Self.expectedFrame.minX) < 0.001 && abs(image.frame.minY - Self.expectedFrame.minY) < 0.001)
        #expect(abs(image.frame.width - Self.expectedFrame.width) < 0.001 && abs(image.frame.height - Self.expectedFrame.height) < 0.001)

        // Palette 2 (white, opaque) inside a glyph, palette 1 (dark box, alpha 200) at the edge.
        let pixels = try Self.pixels(image.image)
        #expect(pixels(4, 4).alpha == 200, "box")
        #expect(pixels(4, 4).red < 30)
        #expect(pixels(16 + 4, 16 + 4).alpha == 255 && pixels(20, 20).red > 220, "glyph ink")
    }

    /// Premultiplied BGRA reader: (x, y) → (red, alpha).
    static func pixels(_ image: CGImage) throws -> (Int, Int) -> (red: Int, alpha: Int) {
        let data = try #require(image.dataProvider?.data as Data?)
        let row = image.bytesPerRow
        return { x, y in
            let offset = y * row + x * 4
            return (Int(data[offset + 2]), Int(data[offset + 3]))
        }
    }

    @Test func theEngineOffersAndShowsPGS() async throws {
        try #require(Fixtures.exists(Self.file), "Run scripts/make-fixtures.sh first.")
        let engine = NativeEngine(muted: true)
        defer { engine.stop() }
        try await engine.load(PlayerSource(url: Fixtures.media(Self.file)), startAt: 0)
        let track = try #require(engine.availableSubtitleTracks.first)
        #expect(engine.availableSubtitleTracks.count == 1)
        #expect(track.language == "eng")
        try await engine.selectSubtitleTrack(track.id)

        await engine.seek(to: 1.0)
        try await waitFor("the PGS image at 1 s") { engine.currentSubtitle?.images.isEmpty == false }
        let shown = try #require(engine.currentSubtitle)
        #expect(shown.plain.isEmpty)
        #expect(abs((shown.images.first?.frame.minX ?? 0) - Self.expectedFrame.minX) < 0.001)

        await engine.seek(to: 1.8)
        try await waitFor("cleared after 1.6 s") { engine.currentSubtitle == nil }

        // Turning subtitles off hides it.
        await engine.seek(to: 1.0)
        try await waitFor("shown again") { engine.currentSubtitle != nil }
        try await engine.selectSubtitleTrack(nil)
        #expect(engine.currentSubtitle == nil)
    }

    func waitFor(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("Timed out waiting for: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: Cue store

    @Test func storeClosesOpenEndedCues() throws {
        let store = SubtitleCueStore()
        let image = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let first = SubtitleCue(start: 1, end: 31, text: SubtitleText(images: [SubtitleImage(image: image, frame: CGRect(x: 0, y: 0.8, width: 0.2, height: 0.1))]))
        store.insert(first, stream: 3)
        store.close(stream: 3, at: 4)
        #expect(store.timeline(for: 3).cues.map(\.end) == [4])
        #expect(store.timeline(for: 3).text(at: 4.5) == nil)
        // Re-reading after a seek: the same event isn't added twice, and closing again changes nothing.
        store.insert(first, stream: 3)
        store.close(stream: 3, at: 4)
        #expect(store.timeline(for: 3).cues.count == 1)
        #expect(store.timeline(for: 3).text(at: 2)?.images.count == 1)
    }

    /// Picture cues are kept only near where the stream is read (they are decoded bitmaps, and a
    /// whole film of them grew memory without end); text cues stay; a seek back re-adds pictures.
    @Test func storeKeepsPictureCuesNearTheReadPosition() throws {
        let store = SubtitleCueStore()
        let image = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        func picture(at start: TimeInterval) -> SubtitleCue {
            SubtitleCue(start: start, end: start + 2, text: SubtitleText(images: [SubtitleImage(image: image, frame: CGRect(x: 0, y: 0.8, width: 0.2, height: 0.1),
                                                                                              contentHash: UInt64(start))]))
        }
        // An hour of a picture stream, a cue every 5 s, plus a text stream.
        for start in stride(from: 0.0, through: 3600, by: 5) {
            store.insert(picture(at: start), stream: 3)
            store.insert(SubtitleCue(start: start, end: start + 2, text: SubtitleText(plain: "line \(Int(start))")), stream: 4)
        }
        let kept = store.timeline(for: 3).cues
        let behind = SubtitleCueStore.pictureWindow.behind
        #expect(kept.count <= Int(behind / 5) + 2)
        #expect(kept.allSatisfy { $0.end >= 3600 - behind })
        #expect(store.timeline(for: 4).cues.count == 721)

        // A seek back to 10 s: the cues there are read and added again, the ones far ahead go.
        let version = store.version(of: 3)
        store.insert(picture(at: 10), stream: 3)
        #expect(store.version(of: 3) > version)
        #expect(store.timeline(for: 3).text(at: 11)?.images.count == 1)
        #expect(store.timeline(for: 3).cues.map(\.start) == [10])
    }
}
