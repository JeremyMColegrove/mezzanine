import Foundation
import Testing
import VideoToolbox
@testable import PlaybackKit

// The rules behind `VideoDecoder` and `VideoFeed`, as plain values: reordering decoded frames,
// when decode failures mean more than a damaged frame, and how far ahead frames go.

@Suite struct FrameReorderTests {
    /// Decode order I P B B (presentation 0, 3, 1, 2), each frame's decode time fed after it.
    /// Returns what came out, in order.
    func run(_ reorder: inout FrameReorder<Double>, _ frames: [(pts: Double, dts: Double?)]) -> [Double] {
        var out: [Double] = []
        for frame in frames {
            reorder.insert(frame.pts, start: frame.pts)
            reorder.fed(decodeTime: frame.dts)
            out += reorder.release()
        }
        return out + reorder.drain()
    }

    @Test func correctDecodeTimesGivePresentationOrder() {
        var reorder = FrameReorder<Double>()
        // Real decode times: dts ≤ pts, increasing.
        let out = run(&reorder, [(0, -1), (3, 0), (1, 1), (2, 2), (6, 3), (4, 4), (5, 5)])
        #expect(out == [0, 1, 2, 3, 4, 5, 6])
        #expect(reorder.trustsDecodeTimes)
        #expect(reorder.misordered == 0)
    }

    @Test func wrongDecodeTimesAreDetectedAndNothingShowsOutOfOrder() {
        var reorder = FrameReorder<Double>()
        // A demuxer that copied pts into dts: the P frame (3) is released before its B frames.
        let out = run(&reorder, [(0, 0), (3, 3), (1, 1), (2, 2), (6, 6), (4, 4), (5, 5), (7, 7), (8, 8), (9, 9)])
        #expect(!reorder.trustsDecodeTimes)
        #expect(reorder.misordered >= 1)
        #expect(out == out.sorted(), "never out of order: late frames are dropped")
    }

    @Test func withoutDecodeTimesFramesWaitForTheDepth() {
        var reorder = FrameReorder<Double>()
        for pts in [0.0, 3, 1, 2] {
            reorder.insert(pts, start: pts)
            reorder.fed(decodeTime: nil)
            let result1 = reorder.release()
            #expect(result1.isEmpty, "held until more than the depth are waiting")
        }
        let result2 = reorder.drain()
        #expect(result2 == [0, 1, 2, 3])
    }

    @Test func eachLaterMisorderDeepensTheHold() {
        var reorder = FrameReorder<Double>()
        reorder.insert(5, start: 5)
        reorder.fed(decodeTime: 5)
        _ = reorder.release()
        reorder.insert(4, start: 4)   // first: stops trusting decode times
        #expect(!reorder.trustsDecodeTimes)
        #expect(reorder.depth == FrameReorder<Double>.fallbackDepth)
        reorder.insert(3, start: 3)   // again: deeper
        #expect(reorder.depth == FrameReorder<Double>.fallbackDepth + 2)
    }

    @Test func aFlushForgetsWhereOutputStood() {
        var reorder = FrameReorder<Double>()
        reorder.insert(10, start: 10)
        reorder.fed(decodeTime: 10)
        let result1 = reorder.release()
        #expect(result1 == [10])
        reorder.flush()
        // A seek back: earlier frames are fine again.
        let result2 = reorder.insert(2, start: 2)
        #expect(result2)
        #expect(reorder.misordered == 0)
    }
}

@Suite struct DecodeFailurePolicyTests {
    let bad = kVTVideoDecoderBadDataErr

    @Test func aDamagedFrameCarriesOn() {
        var policy = DecodeFailurePolicy()
        let action1 = policy.failed(bad)
        #expect(action1 == .carryOn)
        policy.succeeded()
        for _ in 0..<(DecodeFailurePolicy.failureLimit - 1) { let action = policy.failed(bad); #expect(action == .carryOn) }
        #expect(policy.total == DecodeFailurePolicy.failureLimit)
    }

    @Test func aRunRebuildsOnceThenGivesUp() {
        var policy = DecodeFailurePolicy()
        for _ in 0..<(DecodeFailurePolicy.failureLimit - 1) { let action = policy.failed(bad); #expect(action == .carryOn) }
        let action1 = policy.failed(bad)
        #expect(action1 == .rebuild)
        for _ in 0..<(DecodeFailurePolicy.failureLimit - 1) { let action = policy.failed(bad); #expect(action == .carryOn) }
        let action2 = policy.failed(bad)
        #expect(action2 == .giveUp)
    }

    @Test func aMalfunctionRebuildsAtOnce() {
        var policy = DecodeFailurePolicy()
        let action1 = policy.failed(kVTVideoDecoderMalfunctionErr)
        #expect(action1 == .rebuild)
        let action2 = policy.failed(kVTVideoDecoderMalfunctionErr)
        #expect(action2 == .giveUp)
    }

    @Test func recoveringAllowsAnotherRebuild() {
        var policy = DecodeFailurePolicy()
        let action1 = policy.failed(kVTVideoDecoderMalfunctionErr)
        #expect(action1 == .rebuild)
        for _ in 0..<DecodeFailurePolicy.recoveredAfter { policy.succeeded() }
        let action2 = policy.failed(kVTVideoDecoderMalfunctionErr)
        #expect(action2 == .rebuild)
    }

    @Test func aSeekResetsTheRun() {
        var policy = DecodeFailurePolicy()
        for _ in 0..<(DecodeFailurePolicy.failureLimit - 1) { _ = policy.failed(bad) }
        policy.flush()
        let action1 = policy.failed(bad)
        #expect(action1 == .carryOn)
    }
}

@Suite struct FrameLeadTests {
    @Test func framesGoOnlyWithinTheLead() {
        var lead = FrameLead()
        let result1 = lead.mayEnqueue(10.4, now: 10, lead: 0.5, maxFrames: 100)
        #expect(result1)
        let result2 = lead.mayEnqueue(10.6, now: 10, lead: 0.5, maxFrames: 100)
        #expect(!result2)
    }

    @Test func theCountCapsHighFrameRates() {
        // 60 fps: 0.5 s would be 30 frames of 4K.
        var lead = FrameLead()
        var sent = 0
        for index in 0..<30 {
            let start = 10 + Double(index) / 60
            guard lead.mayEnqueue(start, now: 9.99, lead: 0.5, maxFrames: 12) else { break }
            lead.enqueued(start)
            sent += 1
        }
        #expect(sent == 12)
        // The clock moves on: room again.
        let result1 = lead.mayEnqueue(10.25, now: 10.1, lead: 0.5, maxFrames: 12)
        #expect(result1)
    }

    @Test func theCountAppliesBeforeTheClockHasATime() {
        var lead = FrameLead()
        for index in 0..<3 { lead.enqueued(Double(index)) }
        let result1 = lead.mayEnqueue(5, now: .nan, lead: 0.5, maxFrames: 3)
        #expect(!result1)
        let result2 = lead.mayEnqueue(5, now: nil, lead: 0.5, maxFrames: 3)
        #expect(!result2)
        lead.removeAll()
        let result3 = lead.mayEnqueue(5, now: .nan, lead: 0.5, maxFrames: 3)
        #expect(result3)
    }
}
