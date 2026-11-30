import Testing
@testable import AppCore

/// The scrubber's VoiceOver value: words, not a clock face.
@Suite struct SpokenDurationTests {
    @Test func readsAsWords() {
        // DateComponentsFormatter follows the current locale; the shape is what matters here.
        let long = ItemText.spokenDuration(3723)
        #expect(long.contains("1") && long.contains("2") && long.contains("3"))
        #expect(!long.contains(":"))
        #expect(!ItemText.spokenDuration(125).contains(":"))
    }

    @Test func zeroAndBadInputDoNotCrash() {
        #expect(ItemText.spokenDuration(0) == "0 seconds")
        #expect(ItemText.spokenDuration(-.infinity) == "0 seconds")
        #expect(ItemText.spokenDuration(.nan) == "0 seconds")
    }
}
