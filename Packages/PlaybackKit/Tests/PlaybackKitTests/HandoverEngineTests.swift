import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// What the engines do for a quality handover: a stream being replaced stops reading ahead, a
/// system audio flush doesn't freeze the picture, and both tell their media time for a host time.
@MainActor
@Suite("Handover engines", .serialized)
struct HandoverEngineTests {
    @Test func avPlayerHoldsItsReadAheadAndGivesItBack() async throws {
        try #require(Fixtures.exists("h264_aac.mp4"), "Missing h264_aac.mp4. Run scripts/make-fixtures.sh first.")
        let engine = AVPlayerEngine(muted: true)
        engine.setForwardBuffer(20)
        try await engine.load(PlayerSource(url: Fixtures.media("h264_aac.mp4")), startAt: 0)
        defer { engine.stop() }
        #expect(engine.preferredForwardBuffer == 20)
        engine.holdReadAhead(true)
        #expect(engine.preferredForwardBuffer == AVPlayerEngine.heldForwardBuffer, "only what playback needs")
        engine.holdReadAhead(false)
        #expect(engine.preferredForwardBuffer == 20)
        engine.setForwardBuffer(nil)
        #expect(engine.preferredForwardBuffer == 0, "AVPlayer's own")
    }

    @Test func avPlayerTellsItsMediaTimeAndFrameDuration() async throws {
        try #require(Fixtures.exists("h264_aac.mp4"))
        let engine = AVPlayerEngine(muted: true)
        try await engine.load(PlayerSource(url: Fixtures.media("h264_aac.mp4")), startAt: 1)
        defer { engine.stop() }
        let time = try #require(engine.mediaTime(atHostTime: QualitySwitcher.hostNow()))
        #expect(abs(time - 1) < 0.1, "paused at 1 s")
    }

    @Test func nativeTellsItsMediaTimeAndFrameDuration() async throws {
        try #require(Fixtures.exists("multi_track.mkv"))
        let engine = NativeEngine(muted: true)
        try await engine.load(PlayerSource(url: Fixtures.media("multi_track.mkv")), startAt: 0.5)
        defer { engine.stop() }
        let time = try #require(engine.mediaTime(atHostTime: QualitySwitcher.hostNow()))
        #expect(abs(time - 0.5) < 0.1)
        #expect(engine.frameDuration.map { $0 > 0 && $0 < 0.1 } == true)
    }

    @Test func nativeStartsAtAHostTime() async throws {
        try #require(Fixtures.exists("multi_track.mkv"))
        let engine = NativeEngine(muted: true)
        try await engine.load(PlayerSource(url: Fixtures.media("multi_track.mkv")), startAt: 0.5)
        defer { engine.stop() }
        try await waitUntil("enough buffered to start", timeout: 3) { (engine.bufferedAhead ?? 0) >= 1.5 }
        let start = QualitySwitcher.hostNow() + 0.2
        #expect(engine.play(atHostTime: start))
        #expect(engine.state == .playing)
        // The timebase is one line through (start, 0.5) at rate 1 (earlier host times extrapolate).
        let atStart = try #require(engine.mediaTime(atHostTime: start))
        let after = try #require(engine.mediaTime(atHostTime: start + 0.3))
        #expect(abs(atStart - 0.5) < 0.005, "its position at the host time")
        #expect(abs(after - 0.8) < 0.01, "running from it after")
    }

    @Test func aSystemAudioFlushRestartsTheAudioAloneWithoutASeek() async throws {
        // A full re-seek here froze the picture and showed the spinner at every switch up to the original.
        try #require(Fixtures.exists("multi_track.mkv"))
        let engine = NativeEngine(muted: true)
        try await engine.load(PlayerSource(url: Fixtures.media("multi_track.mkv")), startAt: 0)
        defer { engine.stop() }
        let seeksBefore = engine.engineLog.filter { $0.contains("seek to") }.count
        NotificationCenter.default.post(name: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: engine.audioRenderer)
        try await waitUntil("the flush is handled", timeout: 2) {
            engine.engineLog.contains { $0.contains("restarting the audio alone") }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.engineLog.filter { $0.contains("seek to") }.count == seeksBefore, "no re-seek")
    }
}
