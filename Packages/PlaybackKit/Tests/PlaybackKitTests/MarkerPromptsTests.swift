import Foundation
import MediaCore
import Testing
@testable import PlaybackKit

/// The skip and next-up rules as a plain value (`MarkerPrompts`), and seek bookkeeping
/// (`SeekTracker`). `PlaybackSessionTests` covers the same through a session and a fake player.
@Suite struct MarkerPromptsTests {
    static let intro = Marker(kind: .intro, start: 30, end: 90, isFinal: false)
    static let credits = Marker(kind: .credits, start: 950, end: 1_000, isFinal: true)
    static let next = MediaItem(id: ItemID(serverID: "s", key: "2"), type: .episode, title: "Episode 2")
    static let duration: TimeInterval = 1_000

    @Test func theSkipButtonShowsInsideAMarkerAndJumpsToItsEnd() {
        var prompts = MarkerPrompts(markers: [Self.intro])
        let step1 = prompts.update(at: 10, duration: Self.duration)
        #expect(step1.isEmpty)
        #expect(prompts.skipMarker == nil)
        _ = prompts.update(at: 40, duration: Self.duration)
        #expect(prompts.skipMarker == Self.intro)
        let step2 = prompts.skip()
        #expect(step2 == 90)
        #expect(prompts.skipMarker == nil)
        _ = prompts.update(at: 41, duration: Self.duration)
        #expect(prompts.skipMarker == nil, "dismissed while still inside it")
    }

    @Test func autoSkipJumpsOnceAndOffersWatch() {
        var prompts = MarkerPrompts(markers: [Self.intro], autoSkip: [.intro])
        let step3 = prompts.update(at: 31, duration: Self.duration)
        #expect(step3 == [.seek(to: 90)])
        _ = prompts.update(at: 90, duration: Self.duration, seeked: true)
        #expect(prompts.autoSkipped == Self.intro)
        let step4 = prompts.watchSkipped()
        #expect(step4 == 30)
        let step5 = prompts.update(at: 30, duration: Self.duration, seeked: true)
        #expect(step5.isEmpty, "watched: it plays this time")
    }

    @Test func nextUpReplacesSkipCreditsAndAutoplaysOnceAfterTheCountdown() {
        var prompts = MarkerPrompts(markers: [Self.credits], next: Self.next, autoplayNext: true, countdown: 10)
        _ = prompts.update(at: 951, duration: Self.duration)
        #expect(prompts.nextUp == Self.next)
        #expect(prompts.skipMarker == nil)
        #expect(prompts.nextUpAutoplayAt == 960)
        let step6 = prompts.update(at: 960, duration: Self.duration)
        #expect(step6 == [.autoplay(Self.next)])
        let step7 = prompts.update(at: 961, duration: Self.duration)
        #expect(step7.isEmpty, "once")
    }

    @Test func seekingPastTheCountdownWaitsForTheEnd() {
        var prompts = MarkerPrompts(markers: [Self.credits], next: Self.next, autoplayNext: true, countdown: 10)
        let step8 = prompts.update(at: 970, duration: Self.duration, seeked: true)
        #expect(step8.isEmpty)
        #expect(prompts.nextUpAutoplayAt == Self.duration)
        let step9 = prompts.ended()
        #expect(step9 == [.autoplay(Self.next)])
    }

    @Test func withoutMarkersNextUpIsTheLast30Seconds() {
        var prompts = MarkerPrompts(next: Self.next)
        _ = prompts.update(at: 960, duration: Self.duration)
        #expect(prompts.nextUp == nil)
        _ = prompts.update(at: 975, duration: Self.duration)
        #expect(prompts.nextUp == Self.next)
        _ = prompts.update(at: 100, duration: Self.duration, seeked: true)
        #expect(prompts.nextUp == nil, "seeking back takes it away")
    }

    @Test func aDismissedNextUpStaysAway() {
        var prompts = MarkerPrompts(markers: [Self.credits], next: Self.next, autoplayNext: true)
        _ = prompts.update(at: 951, duration: Self.duration)
        prompts.dismissNextUp()
        let step10 = prompts.update(at: 990, duration: Self.duration)
        #expect(step10.isEmpty)
        #expect(prompts.nextUp == nil)
        let step11 = prompts.ended()
        #expect(step11.isEmpty)
    }

    @Test func theFinalCreditsAreNeverAutoSkipped() {
        var prompts = MarkerPrompts(markers: [Self.credits], autoSkip: [.credits])
        let step12 = prompts.update(at: 960, duration: Self.duration)
        #expect(step12.isEmpty)
        #expect(prompts.skipMarker == Self.credits, "a movie's credits: the button, not a jump")
    }
}

@Suite struct SeekTrackerTests {
    @Test func reportsFromBeforeTheLandingAreStale() {
        var seeks = SeekTracker()
        seeks.seek(to: 300, now: 0)
        let step13 = seeks.isStale(12, now: 1)
        #expect(step13)
        let step14 = seeks.isStale(299, now: 1)
        #expect(!step14, "near the target: landed")
        let step15 = seeks.isStale(12, now: 2)
        #expect(!step15, "no longer filtering")
    }

    @Test func aSeekThatNeverLandsStopsFilteringAfterAWhile() {
        var seeks = SeekTracker()
        seeks.seek(to: 300, now: 0)
        let step16 = seeks.isStale(12, now: SeekTracker.giveUp + 1)
        #expect(!step16)
    }

    @Test func aSeekWhileOpeningMovesTheStartAndHidesThePicture() {
        var seeks = SeekTracker()
        let step17 = seeks.seekWhileOpening(to: 50, now: 0)
        #expect(!step17, "nothing is opening")
        seeks.beginOpening(at: 600)
        let step18 = seeks.seekWhileOpening(to: 50, now: 0)
        #expect(step18)
        #expect(seeks.hidesPicture)
        seeks.playerChanged()
        #expect(seeks.target == 50, "the opening player's seek")
        let step19 = seeks.takeStart()
        #expect(step19 == 50)
        seeks.landed()
        #expect(!seeks.hidesPicture)
    }

    @Test func aSeekWhileReopeningMovesWhereTheNewStreamStarts() {
        var seeks = SeekTracker()
        seeks.beginReopening(at: 100)
        seeks.seek(to: 200, now: 0)
        #expect(seeks.reopening == 200)
        seeks.endReopening()
        seeks.seek(to: 300, now: 0)
        #expect(seeks.reopening == nil)
    }
}
