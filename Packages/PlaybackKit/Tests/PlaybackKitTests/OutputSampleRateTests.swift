import Foundation
import MediaCore
import Testing
@testable import PlaybackKit

@Suite struct SampleRateChoiceTests {
    static let common: [ClosedRange<Double>] = [44_100...44_100, 48_000...48_000, 88_200...88_200, 96_000...96_000]

    @Test(arguments: [
        (48_000.0, common, 48_000.0),          // the track's own
        (44_100, common, 44_100),
        (96_000, common, 96_000),
        (192_000, common, 96_000),              // too high: the highest of its family, an exact halving
        (176_400, common, 88_200),
        (44_100, [48_000...48_000, 96_000...96_000], nil),   // no 44.1 family: leave the output alone
        (44_100, [48_000...48_000, 88_200...88_200], 88_200), // an exact doubling
        (48_000, [8_000...192_000], 48_000),    // a continuous range
        (96_000, [], 96_000),                   // unknown output (audio session): ask for the track's own
        (0, common, nil),
    ] as [(Double, [ClosedRange<Double>], Double?)])
    func choice(rate: Double, supported: [ClosedRange<Double>], expected: Double?) {
        #expect(SampleRateChoice.choose(for: rate, supported: supported) == expected)
    }
}

@MainActor
final class FakeOutputRate: OutputSampleRateControl {
    var calls: [String] = []
    func match(_ hertz: Double) { calls.append("match \(Int(hertz))") }
    func restore() { calls.append("restore") }
    func restoreNow() { calls.append("restoreNow") }
}

@MainActor
@Suite struct OutputSampleRateSessionTests {
    let server = FakeServer()

    func session(rates: [String: Int]) -> (PlaybackSession, FakeOutputRate, MediaItemDetail) {
        var detail = Episode.detail()
        for index in detail.item.media[0].parts[0].streams.indices {
            let stream = detail.item.media[0].parts[0].streams[index]
            detail.item.media[0].parts[0].streams[index].samplingRate = rates[stream.id]
        }
        let session = PlaybackSession(backend: server) { FakePlayer(engine: $0) }
        let output = FakeOutputRate()
        session.outputRate = output
        return (session, output, detail)
    }

    @Test func aDecodedTrackSetsItsRateAndStopGivesItBack() async throws {
        let (session, output, detail) = session(rates: ["a-en": 96_000, "a-fr": 48_000])
        try await session.start(detail)
        #expect(output.calls == ["match 96000"])
        await session.stop()
        #expect(output.calls == ["match 96000", "restore"])
    }

    @Test func switchingTrackMatchesTheNewOne() async throws {
        let (session, output, detail) = session(rates: ["a-en": 96_000, "a-dts": 44_100])
        try await session.start(detail)
        try await session.selectAudio(try #require(session.audioStreams.first { $0.id == "a-dts" }))
        #expect(output.calls.last == "match 44100")
    }

    /// E-AC3 is bitstreamed to the receiver at its own rate: the output gets its original rate
    /// back at once, not the decoded track's from before.
    @Test func aBitstreamedTrackRestoresTheOutputAtOnce() async throws {
        let (session, output, detail) = session(rates: ["a-en": 96_000, "a-fr": 44_100])
        try await session.start(detail)
        try await session.selectAudio(try #require(session.audioStreams.first { $0.id == "a-fr" }))
        #expect(output.calls == ["match 96000", "restoreNow"])
    }

    @Test func aFileThatNeverOpensGivesTheRateBack() async throws {
        let (_, output, detail) = session(rates: ["a-en": 96_000])
        let session = PlaybackSession(backend: server) { engine in
            let player = FakePlayer(engine: engine)
            player.loadError = .cannotOpen("broken")
            return player
        }
        session.outputRate = output
        await #expect(throws: (any Error).self) { try await session.start(detail) }
        #expect(output.calls.first == "match 96000")
        #expect(output.calls.last == "restore")
        output.calls = []
        await session.stop()
        #expect(output.calls == ["restore"])
    }

    @Test func anUnknownRateLeavesTheOutputAlone() async throws {
        let (session, output, detail) = session(rates: [:])
        try await session.start(detail)
        #expect(output.calls.isEmpty)
    }
}
