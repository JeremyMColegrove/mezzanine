import Testing
@testable import PlaybackKit

/// The TV keeps the original stream's mode while the server's conversion plays (`DisplayModeHold`).
@Suite struct DisplayModeHoldTests {
    @Test func aConversionKeepsTheOriginalsMode() {
        var hold = DisplayModeHold<String>()
        hold.streamWillChange(playing: "dolbyVision", fromConversion: false, toConversion: true)
        #expect(hold.mode(playing: "sdr", isConversion: true) == "dolbyVision")
    }

    @Test func aConversionAfterAConversionStillKeepsIt() {
        var hold = DisplayModeHold<String>()
        hold.streamWillChange(playing: "dolbyVision", fromConversion: false, toConversion: true)
        hold.streamWillChange(playing: "sdr", fromConversion: true, toConversion: true)
        #expect(hold.mode(playing: "sdr", isConversion: true) == "dolbyVision")
    }

    @Test func backToTheOriginalUsesItsOwnMode() {
        var hold = DisplayModeHold<String>()
        hold.streamWillChange(playing: "dolbyVision", fromConversion: false, toConversion: true)
        hold.streamWillChange(playing: "sdr", fromConversion: true, toConversion: false)
        #expect(hold.held == nil)
        #expect(hold.mode(playing: "hdr10", isConversion: false) == "hdr10")
    }

    @Test func startingOnAConversionAsksForTheOriginalsModeAtOnce() {
        var hold = DisplayModeHold<String>()
        hold.expect(original: "dolbyVision")
        hold.streamWillChange(playing: nil, fromConversion: false, toConversion: true)
        #expect(hold.mode(playing: "sdr", isConversion: true) == "dolbyVision")
        hold.streamWillChange(playing: "sdr", fromConversion: true, toConversion: false)
        #expect(hold.mode(playing: "dolbyVision2", isConversion: false) == "dolbyVision2", "the original's own, once it plays")
    }

    @Test func startingOnAConversionWithoutAKnownOriginalAsksForItsOwnMode() {
        var hold = DisplayModeHold<String>()
        hold.streamWillChange(playing: nil, fromConversion: false, toConversion: true)
        #expect(hold.mode(playing: "sdr", isConversion: true) == "sdr")
    }

    @Test func anOriginalWithoutAModeLeavesTheConversionsOwn() {
        // Match Content off: the original asked for nothing, and so does the conversion.
        var hold = DisplayModeHold<String>()
        hold.streamWillChange(playing: nil, fromConversion: false, toConversion: true)
        #expect(hold.mode(playing: nil, isConversion: true) == nil)
    }

    @Test func anOriginalAsksForItsModeWhileItOpens() {
        // The TV switches while the file loads, not once it plays.
        var hold = DisplayModeHold<String>()
        hold.expect(original: "dolbyVision")
        #expect(hold.mode(playing: nil, isConversion: false) == "dolbyVision")
        #expect(hold.mode(playing: "hdr10", isConversion: false) == "hdr10", "the engine's own once open (a fallback engine's)")
    }
}
