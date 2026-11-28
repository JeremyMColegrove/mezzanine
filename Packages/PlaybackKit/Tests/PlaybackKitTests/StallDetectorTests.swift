import Testing
@testable import PlaybackKit

@Suite struct StallDetectorTests {
    @Test func twoStallsOverTwoSecondsWithinAMinute() {
        var detector = StallDetector()
        detector.bufferingStarted(at: 0)
        let due1 = detector.bufferingEnded(at: 2.1)
        #expect(!due1)
        detector.bufferingStarted(at: 50)
        let due2 = detector.bufferingEnded(at: 52.5)
        #expect(due2)
        // Counting starts over after a step-down is due.
        detector.bufferingStarted(at: 60)
        let due3 = detector.bufferingEnded(at: 63)
        #expect(!due3)
    }

    @Test func exactlyTwoSecondsIsNotAStall() {
        var detector = StallDetector()
        for start in [0.0, 10, 20] {
            detector.bufferingStarted(at: start)
            let due4 = detector.bufferingEnded(at: start + 2)
            #expect(!due4)
        }
    }

    @Test func aLongStallCountsOnce() {
        var detector = StallDetector()
        detector.bufferingStarted(at: 0)
        let due5 = detector.check(at: 3)
        #expect(!due5)
        let due6 = detector.check(at: 10)
        #expect(!due6)
        let due7 = detector.bufferingEnded(at: 20)
        #expect(!due7)
    }

    @Test func stallsFurtherApartThanTheWindow() {
        var detector = StallDetector()
        detector.bufferingStarted(at: 0)
        _ = detector.bufferingEnded(at: 3)
        detector.bufferingStarted(at: 70)
        let due8 = detector.bufferingEnded(at: 73)
        #expect(!due8)
    }
}
