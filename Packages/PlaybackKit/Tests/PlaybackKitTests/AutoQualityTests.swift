import Foundation
import MediaCore
import Testing
@testable import PlaybackKit

@Suite struct AutoQualityTests {
    static let file = 10_000            // a 10 Mbps file
    static let choices = StreamQuality.choices(forFileBitrate: file)
    static let q8 = StreamQuality(maxBitrate: 8_000, maxHeight: 1080)
    static let q4 = StreamQuality(maxBitrate: 4_000, maxHeight: 720)

    /// Feeds `seconds` samples a second apart; returns the first switch.
    static func run(_ auto: inout AutoQuality, from start: TimeInterval = 0, seconds: Int, current: StreamQuality,
                    buffer: (Int) -> TimeInterval, mbps: Double) -> (at: Int, decision: AutoQuality.Decision)? {
        for second in 0..<seconds {
            let sample = AutoQuality.Sample(time: start + Double(second), isPlaying: true, bufferedAhead: buffer(second),
                                            networkSpeed: mbps * 1_000_000)
            let decision = auto.decide(sample, current: current, choices: choices, fileBitrate: file)
            if decision != AutoQuality.Decision.stay { return (second, decision) }
        }
        return nil
    }

    @Test func aFastEnoughConnectionStaysOriginal() {
        var auto = AutoQuality()
        #expect(Self.run(&auto, seconds: 300, current: .original, buffer: { _ in 20 }, mbps: 12) == nil)
    }

    @Test func aDeepBufferRidesOutASlightlySlowConnection() {
        var auto = AutoQuality()
        // 9.5 Mbps for a 10 Mbps file drains 0.05 s/s: 300 s of buffer lasts 6000 s.
        #expect(Self.run(&auto, seconds: 120, current: .original, buffer: { _ in 300 }, mbps: 9.5) == nil)
    }

    @Test func aDrainingBufferStepsDownEarlyAndSeamlessly() throws {
        var auto = AutoQuality()
        // 6 Mbps for 10 Mbps: drains 0.4 s/s; 30 s of buffer empties in 75 s (< 90): step down after 5 samples.
        let result = try #require(Self.run(&auto, seconds: 30, current: .original, buffer: { 30 - Double($0) * 0.4 }, mbps: 6))
        #expect(result.at == 4)
        #expect(result.decision == AutoQuality.Decision.switchTo(Self.q4, urgent: false), "4 Mbps fits 70 % of 6 Mbps; 8 doesn't")
    }

    @Test func aNearlyEmptyBufferIsUrgent() {
        var auto = AutoQuality()
        let result = Self.run(&auto, seconds: 3, current: .original, buffer: { _ in 4 }, mbps: 9)
        #expect(result?.at == 0)
        #expect(result?.decision == AutoQuality.Decision.switchTo(Self.q4, urgent: true), "70 % of 9 Mbps fits 4, not 8")
    }

    @Test func noisyMomentsDontSwitch() {
        var auto = AutoQuality()
        // Every other second slow: never five draining samples in a row.
        for second in 0..<60 {
            let slow = second % 2 == 0
            let sample = AutoQuality.Sample(time: Double(second), isPlaying: true, bufferedAhead: 40,
                                            networkSpeed: (slow ? 3 : 20) * 1_000_000)
            #expect(auto.decide(sample, current: .original, choices: Self.choices, fileBitrate: Self.file) == .stay)
        }
    }

    @Test func climbsStraightToWhatTheConnectionCarries() throws {
        var auto = AutoQuality()
        // On 4 Mbps with 20 Mbps measured: the original (10 Mbps) needs 16 with margin. Waits 10 s of it.
        let result = try #require(Self.run(&auto, from: 100, seconds: 60, current: Self.q4, buffer: { _ in 20 }, mbps: 20))
        #expect(result.at == 10)
        #expect(result.decision == AutoQuality.Decision.switchTo(.original, urgent: false), "not one rung at a time")
    }

    @Test func climbsOnlyAsFarAsFitsAndSettlesFirst() throws {
        var auto = AutoQuality()
        // 14 Mbps: 8 Mbps needs 12.8 with margin, the original 16.
        let first = try #require(Self.run(&auto, from: 100, seconds: 60, current: StreamQuality.ladder.last!,
                                          buffer: { _ in 20 }, mbps: 14))
        #expect(first.decision == AutoQuality.Decision.switchTo(Self.q8, urgent: false))
        // Faster still: the original, but not within `settle` of the last switch.
        let next = try #require(Self.run(&auto, from: 100 + Double(first.at) + 1, seconds: 60, current: Self.q8,
                                         buffer: { _ in 20 }, mbps: 30))
        #expect(next.decision == AutoQuality.Decision.switchTo(.original, urgent: false))
        #expect(next.at >= 19, "settles 20 s after a switch")
    }

    @Test func aShortBufferDoesntClimb() {
        var auto = AutoQuality()
        // Not enough buffered for a seamless switch: wait.
        #expect(Self.run(&auto, from: 100, seconds: 60, current: Self.q4, buffer: { _ in 10 }, mbps: 50) == nil)
    }

    @Test func pausedOrUnknownNeverSwitches() {
        var auto = AutoQuality()
        let paused = AutoQuality.Sample(time: 0, isPlaying: false, bufferedAhead: 1, networkSpeed: 1)
        let unknown = AutoQuality.Sample(time: 1, isPlaying: true, bufferedAhead: 1, networkSpeed: nil)
        #expect(auto.decide(paused, current: .original, choices: Self.choices, fileBitrate: Self.file) == .stay)
        #expect(auto.decide(unknown, current: .original, choices: Self.choices, fileBitrate: Self.file) == .stay)
    }

    @Test func theWholeFileBufferedNeverStepsDown() {
        var auto = AutoQuality()
        #expect(Self.run(&auto, seconds: 30, current: .original, buffer: { _ in .infinity }, mbps: 1) == nil)
    }

    @Test func aStallStepsDownToWhatFits() {
        var auto = AutoQuality()
        #expect(auto.stalled(at: 0, current: .original, choices: Self.choices, fileBitrate: Self.file, speed: 3_000_000)
                == StreamQuality(maxBitrate: 2_000, maxHeight: 720))
        #expect(auto.stalled(at: 0, current: StreamQuality.ladder.last!, choices: StreamQuality.ladder, fileBitrate: nil, speed: nil) == nil)
    }

    // MARK: Starting quality

    @Test(arguments: [
        (nil, nil as Int?),              // nothing measured: the original
        (50.0, nil),                     // plenty: the original (10 Mbps ≤ 75 % of 50)
        (14.0, nil),                     // 10.5 fits 75 % of 14: the original
        (12.0, 8_000),                   // 9 Mbps of room: 8 Mbps
        (6.0, 4_000),
        (2.0, 1_000),
        (0.5, 1_000),                    // below everything: the lowest
        (0, 1_000),                      // too slow to measure: the lowest
    ] as [(Double?, Int?)])
    func startsOnWhatTheConnectionCarries(mbps: Double?, expected: Int?) {
        let quality = AutoQuality.startQuality(estimate: mbps.map { $0 * 1_000_000 }, choices: Self.choices, fileBitrate: Self.file)
        #expect(quality.maxBitrate == expected)
    }

    @Test func anOriginalOfUnknownBitrateNeedsTheBestConversionsSpeed() throws {
        let choices = StreamQuality.choices(forFileBitrate: nil)
        let best = try #require(choices.first { !$0.isOriginal }?.maxBitrate)
        let plenty = Double(best) * 1000 * 2
        #expect(AutoQuality.startQuality(estimate: plenty, choices: choices, fileBitrate: nil) == .original)
        #expect(AutoQuality.startQuality(estimate: nil, choices: choices, fileBitrate: nil) == .original)
        #expect(AutoQuality.startQuality(estimate: 50_000, choices: choices, fileBitrate: nil) == choices.last)
        #expect(AutoQuality.startQuality(estimate: 0, choices: choices, fileBitrate: nil) == choices.last)
    }
}
