import Foundation
import Testing
@testable import PlaybackKit

/// The cut between two streams lands on a frame boundary: the last frame shown is the old
/// stream's N, the next the new stream's N + 1.
@Suite struct FrameCutTests {
    /// Feeds `cut` one refresh at a time (`refresh` apart, from media time `start` on the old
    /// stream, the new one `drift` ahead) until it cuts. Returns the refresh's old media time
    /// and the frames either side.
    func run(fps: Double, refresh: TimeInterval, drift: TimeInterval, start: TimeInterval = 600.003,
             limit: Int = 200) -> (time: TimeInterval, frames: (old: Int, new: Int))? {
        var cut = FrameCut(frameDuration: 1 / fps)
        for index in 0..<limit {
            let old = start + Double(index) * refresh
            if cut.isCut(old: old, new: old + drift), let frames = cut.cutFrames { return (old, frames) }
        }
        return nil
    }

    @Test(arguments: [23.976, 24, 25, 29.97, 50, 59.94])
    func cutsWhereTheOldStreamMovesOnAt60Hz(_ fps: Double) throws {
        for drift in stride(from: 0.0, through: 0.004, by: 0.001) {
            let result = try #require(run(fps: fps, refresh: 1 / 60, drift: drift))
            #expect(result.frames.new == result.frames.old + 1, "\(fps) fps, +\(drift * 1000) ms: N then N + 1")
            // That refresh is the first to show frame N + 1 on the old stream.
            #expect(FrameCut.frame(at: result.time, duration: 1 / fps) == result.frames.new)
            #expect(FrameCut.frame(at: result.time - 1 / 60, duration: 1 / fps) == result.frames.old)
        }
    }

    @Test(arguments: [23.976, 24, 25, 50, 59.94])
    func cutsAtTheNextFrameWhenTheDisplayMatchesTheFrameRate(_ fps: Double) throws {
        let result = try #require(run(fps: fps, refresh: 1 / fps, drift: 0.002))
        #expect(result.frames.new == result.frames.old + 1)
    }

    @Test func aNewStreamBehindByAHairWaitsForAFrameItIsOnToo() throws {
        // 4 ms behind, and each refresh just past a boundary: the new stream still shows frame N
        // there, so the cut waits (up to `patience` frame changes), then goes ahead anyway.
        var cut = FrameCut(frameDuration: 1 / 24)
        var cuts = 0
        for index in 0..<10 {
            let old = 600 + Double(index) / 24 + 0.001
            if cut.isCut(old: old, new: old - 0.004) {
                cuts = index
                break
            }
        }
        #expect(cuts == cut.patience + 1, "after \(cut.patience) frame changes without a match")
    }

    @Test func noTimesNoCut() {
        var cut = FrameCut(frameDuration: 1 / 24)
        let noOld = cut.isCut(old: nil, new: 1)
        let noNew = cut.isCut(old: 1, new: nil)
        let first = cut.isCut(old: 600, new: 600)
        #expect(!noOld)
        #expect(!noNew)
        #expect(!first, "the first refresh only sets where it starts")
    }
}
