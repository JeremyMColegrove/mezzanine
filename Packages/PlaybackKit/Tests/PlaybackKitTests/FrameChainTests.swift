import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import PlaybackKit

/// The picture steps after decoding (`FrameChain`), with fake stages: any number of pictures out
/// per picture in, lookahead held until drained, flushed on seeks, a failing stage left out.
@Suite struct FrameChainTests {
    static func frame(_ second: Double, width: Int = 16) -> VideoFrame {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, 16, kCVPixelFormatType_32BGRA, nil, &pixels)
        return VideoFrame(pixels: pixels!, presentation: CMTime(seconds: second, preferredTimescale: 600),
                          duration: CMTime(seconds: 1.0 / 24, preferredTimescale: 600))
    }

    static let format = FrameFormat(width: 1920, height: 1080, frameRate: 24)

    /// 2× interpolation: the picture, then one halfway to the next.
    final class Doubler: FrameStage {
        let name = "Doubler"
        func configure(input: FrameFormat) throws -> FrameFormat {
            var output = input
            output.frameRate = input.frameRate.map { $0 * 2 }
            return output
        }
        func process(_ frame: VideoFrame) throws -> [VideoFrame] {
            let half = CMTimeMultiplyByRatio(frame.duration, multiplier: 1, divisor: 2)
            return [VideoFrame(pixels: frame.pixels, presentation: frame.presentation, duration: half),
                    VideoFrame(pixels: frame.pixels, presentation: frame.presentation + half, duration: half)]
        }
    }

    /// Holds one picture back (looks one ahead).
    final class Lookahead: FrameStage {
        let name = "Lookahead"
        var held: VideoFrame?
        var latency: TimeInterval { 1.0 / 24 }
        func process(_ frame: VideoFrame) throws -> [VideoFrame] {
            defer { held = frame }
            return held.map { [$0] } ?? []
        }
        func flush() { held = nil }
        func drain() -> [VideoFrame] {
            defer { held = nil }
            return held.map { [$0] } ?? []
        }
    }

    struct Broken: Error, CustomStringConvertible { var description: String { "no GPU" } }

    final class FailsOnSecond: FrameStage {
        let name = "Flaky"
        var count = 0
        func process(_ frame: VideoFrame) throws -> [VideoFrame] {
            count += 1
            if count == 2 { throw Broken() }
            return [frame]
        }
    }

    final class CannotConfigure: FrameStage {
        let name = "Picky"
        func configure(input: FrameFormat) throws -> FrameFormat { throw Broken() }
        func process(_ frame: VideoFrame) throws -> [VideoFrame] { [frame] }
    }

    @Test func anEmptyChainAndPassthroughChangeNothing() {
        let frame = Self.frame(1)
        for chain in [FrameChain(), FrameChain([PassthroughStage()])] {
            #expect(chain.configure(input: Self.format) == Self.format)
            let out = chain.process(frame)
            #expect(out.count == 1 && out[0].pixels === frame.pixels && out[0].presentation == frame.presentation)
            #expect(chain.drain().isEmpty)
        }
    }

    @Test func oneInTwoOutRaisesTheFrameRate() {
        let chain = FrameChain([Doubler()])
        #expect(chain.configure(input: Self.format).frameRate == 48)
        let out = chain.process(Self.frame(1))
        #expect(out.map(\.start) == [1, 1 + 1.0 / 48])
    }

    @Test func lookaheadIsHeldUntilTheEndAndForgottenOnASeek() {
        let lookahead = Lookahead()
        let chain = FrameChain([lookahead, Doubler()])
        #expect(chain.latency == 1.0 / 24)
        #expect(chain.process(Self.frame(1)).isEmpty, "filling the lookahead")
        #expect(chain.process(Self.frame(2)).map(\.start) == [1, 1 + 1.0 / 48])
        // The end of the file: the held picture comes out through the later stages.
        #expect(chain.drain().map(\.start) == [2, 2 + 1.0 / 48])
        _ = chain.process(Self.frame(3))
        chain.flush()
        #expect(chain.drain().isEmpty, "a seek dropped the held picture")
    }

    @Test func aFailingStageIsLeftOutAndPicturesGoOn() {
        let chain = FrameChain([FailsOnSecond(), PassthroughStage()])
        #expect(chain.process(Self.frame(1)).count == 1)
        #expect(chain.process(Self.frame(2)).count == 1, "the picture goes on without the failed stage")
        #expect(chain.report.stages.map(\.name) == ["Passthrough"])
        #expect(chain.report.leftOut.map(\.name) == ["Flaky"])
        #expect(chain.report.leftOut.first?.reason == "no GPU")
    }

    @Test func aStageThatCannotTakeTheFormatIsLeftOut() {
        let chain = FrameChain([CannotConfigure(), Doubler()])
        #expect(chain.configure(input: Self.format).frameRate == 48)
        #expect(chain.report.stages.map(\.name) == ["Doubler"])
        #expect(chain.report.leftOut.map(\.name) == ["Picky"])
    }

    @Test func aNewPictureKeepsTheMetadata() {
        let frame = Self.frame(1)
        CVBufferSetAttachment(frame.pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
                              .shouldPropagate)
        let replaced = frame.replacingPixels(Self.frame(1, width: 32).pixels)
        let transfer = CVBufferCopyAttachment(replaced.pixels, kCVImageBufferTransferFunctionKey, nil)
        #expect(transfer as? String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(replaced.presentation == frame.presentation)
    }

    @Test func noStageIsBuiltYet() {
        #expect(FrameStageFactory.chain(for: [.upscale(toHeight: 2160), .sharpen(strength: 0.5)]).isEmpty)
    }

    @Test func theSinkWrapsPicturesForTheRenderer() throws {
        let sink = RendererSink()
        let frame = Self.frame(3)
        let buffer = try #require(sink.sampleBuffer(frame))
        #expect(CMSampleBufferGetPresentationTimeStamp(buffer) == frame.presentation)
        #expect(CMSampleBufferGetImageBuffer(buffer) === frame.pixels)
    }
}
