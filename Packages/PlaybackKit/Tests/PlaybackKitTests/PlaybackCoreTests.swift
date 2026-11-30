import CoreMedia
import Foundation
import Testing
@testable import PlaybackKit

// The native engine's transport rules, without FFmpeg or renderers: `BufferPolicy` and
// `PlaybackCore` against a fake clock and pipeline, `PipelineState` as a plain value.

@Suite struct BufferPolicyTests {
    let policy = BufferPolicy()

    @Test func playingWithEnoughBufferCarriesOn() {
        let buffer = BufferStatus(bufferedUntil: 12, endOfFile: false, endTime: 0)
        #expect(policy.decide(state: .playing, time: 10, buffer: buffer, duration: 100) == .none)
    }

    @Test func runningDryStalls() {
        let buffer = BufferStatus(bufferedUntil: 10.05, endOfFile: false, endTime: 0)
        #expect(policy.decide(state: .playing, time: 10, buffer: buffer, duration: 100) == .stall)
    }

    @Test func bufferingResumesOnlyWithEnoughAhead() {
        let short = BufferStatus(bufferedUntil: 11, endOfFile: false, endTime: 0)
        let enough = BufferStatus(bufferedUntil: 11.5, endOfFile: false, endTime: 0)
        #expect(policy.decide(state: .buffering, time: 10, buffer: short, duration: 100) == .none)
        #expect(policy.decide(state: .buffering, time: 10, buffer: enough, duration: 100) == .resume)
    }

    @Test func theEndOfTheFileResumesBufferingAndNeverStalls() {
        let buffer = BufferStatus(bufferedUntil: 90.02, endOfFile: true, endTime: 95)
        #expect(policy.decide(state: .buffering, time: 90, buffer: buffer, duration: 100) == .resume)
        #expect(policy.decide(state: .playing, time: 90, buffer: buffer, duration: 100) == .none)
    }

    @Test func endsAtTheLastSampleNotTheMetadataDuration() {
        let buffer = BufferStatus(bufferedUntil: 95, endOfFile: true, endTime: 95)
        #expect(policy.decide(state: .playing, time: 94.96, buffer: buffer, duration: 100) == .end(at: 95))
        // Without a last sample time: the duration.
        let unknown = BufferStatus(bufferedUntil: 100, endOfFile: true, endTime: 0)
        #expect(policy.decide(state: .playing, time: 99.99, buffer: unknown, duration: 100) == .end(at: 100))
    }

    @Test func aSeekStartsTheClockOnlyWithEnoughBuffered() {
        #expect(!policy.canStart(from: 10, buffer: BufferStatus(bufferedUntil: 10.04, endOfFile: false, endTime: 0)))
        #expect(policy.canStart(from: 10, buffer: BufferStatus(bufferedUntil: 11.5, endOfFile: false, endTime: 0)))
        #expect(policy.canStart(from: 10, buffer: BufferStatus(bufferedUntil: 10, endOfFile: true, endTime: 10)))
    }
}

final class FakeClock: TransportClock {
    var time: TimeInterval = 0
    var rate: Float = 0
    func hold(at time: TimeInterval) { self.time = time; rate = 0 }
    func run(at time: TimeInterval, rate: Float) { self.time = time; self.rate = rate }
    private(set) var startedAtHostTime: TimeInterval?
    func run(at time: TimeInterval, rate: Float, atHostTime hostTime: TimeInterval) {
        run(at: time, rate: rate)
        startedAtHostTime = hostTime
    }
}

final class FakePipeline: SeekablePipeline {
    var seeks: [TimeInterval] = []
    var buffer = BufferStatus(bufferedUntil: 0, endOfFile: false, endTime: 0)
    func requestSeek(to time: TimeInterval) -> Int {
        seeks.append(time)
        buffer = BufferStatus(bufferedUntil: time + 5, endOfFile: false, endTime: 0)
        return seeks.count
    }
}

@MainActor
@Suite struct PlaybackCoreTests {
    let clock = FakeClock()
    let pipeline = FakePipeline()
    let states = StateLog()
    let core: PlaybackCore

    final class StateLog { var values: [PlayerState] = [] }

    init() {
        let states = states
        core = PlaybackCore(clock: clock, onState: { states.values.append($0) })
        core.beginLoading()
        core.attach(pipeline)
        core.duration = 100
    }

    /// Seeks and lets the pipeline answer with the preroll.
    func seek(to time: TimeInterval, reason: SeekRequest.Reason = .user) async {
        let task = Task { await core.seek(SeekRequest(target: time, reason: reason)) }
        await Task.yield()
        core.prerolled(pipeline.seeks.count)
        await task.value
    }

    @Test func loadingThenReadyThenPlaying() async {
        await seek(to: 30, reason: .opening)
        core.loaded()
        core.play()
        #expect(states.values == [.loading, .paused, .playing])
        #expect(clock.rate == 1)
        #expect(core.currentTime == 30)
    }

    @Test func pauseStopsExactlyWhereTheClockIs() async {
        await seek(to: 0, reason: .opening)
        core.loaded()
        core.play()
        clock.time = 12.345
        core.pause()
        #expect(core.state == .paused)
        #expect(core.currentTime == 12.345)
        #expect(clock.rate == 0)
    }

    @Test func aSeekWhilePlayingWaitsForTheBufferWhenItIsShort() async {
        await seek(to: 0, reason: .opening)
        core.loaded()
        core.play()
        pipeline.buffer = BufferStatus(bufferedUntil: 0, endOfFile: false, endTime: 0)
        let task = Task { await core.seek(SeekRequest(target: 50, reason: .user)) }
        await Task.yield()
        pipeline.buffer = BufferStatus(bufferedUntil: 50.2, endOfFile: false, endTime: 0)
        core.prerolled(pipeline.seeks.count)
        await task.value
        #expect(core.state == .buffering, "only the first frame is in")
        pipeline.buffer = BufferStatus(bufferedUntil: 52, endOfFile: false, endTime: 0)
        clock.time = 50
        core.updateTime()
        core.advance(pipeline.buffer)
        #expect(core.state == .playing)
        #expect(clock.rate == 1)
    }

    @Test func aNewerSeekSupersedesOneStillWaiting() async {
        await seek(to: 0, reason: .opening)
        core.loaded()
        core.play()
        let first = Task { await core.seek(SeekRequest(target: 10, reason: .user)) }
        await Task.yield()
        let second = Task { await core.seek(SeekRequest(target: 70, reason: .user)) }
        await Task.yield()
        await first.value   // returned without its preroll
        #expect(clock.time == 70, "the superseded seek left the clock alone")
        core.prerolled(pipeline.seeks.count)
        await second.value
        #expect(clock.time == 70)
        #expect(core.currentTime == 70)
        #expect(core.state == .playing)
    }

    @Test func endsAtTheEndAndASeekMakesItPausedAgain() async {
        await seek(to: 0, reason: .opening)
        core.loaded()
        core.play()
        clock.time = 99.99
        core.updateTime()
        core.advance(BufferStatus(bufferedUntil: 100, endOfFile: true, endTime: 100))
        #expect(core.state == .ended)
        #expect(core.intent == .pause)
        await seek(to: 99.99, reason: .redisplay)
        #expect(core.state == .ended, "re-showing the picture leaves it ended")
        await seek(to: 20)
        #expect(core.state == .paused)
    }

    @Test func catchUpRateOnlyWhilePlayingAndAllowed() async {
        await seek(to: 0, reason: .opening)
        core.loaded()
        #expect(!core.setCatchUpRate(1.05, allowed: true), "paused")
        core.play()
        #expect(!core.setCatchUpRate(1.05, allowed: false), "passthrough audio")
        #expect(core.setCatchUpRate(1.05, allowed: true))
        #expect(clock.rate == 1.05)
        core.pause()
        #expect(core.setCatchUpRate(1, allowed: false), "back to 1 works in any state")
        core.play()
        #expect(clock.rate == 1)
    }

    @Test func failingStopsTheClockAndPlayIsIgnored() async {
        await seek(to: 0, reason: .opening)
        core.loaded()
        core.play()
        core.fail(.network("gone"))
        #expect(clock.rate == 0)
        core.play()
        #expect(core.state == .failed(.network("gone")))
    }

    @Test func failingReleasesAWaitingSeekWithoutStartingTheClock() async {
        // The video can't be decoded, so the opening seek's frame never arrives: `load` must hear
        // about the failure now (and fall back), not after the seek timeout.
        let began = ContinuousClock.now
        let task = Task { await core.seek(SeekRequest(target: 40, reason: .opening)) }
        await Task.yield()
        core.fail(.engine("the video can't be decoded"))
        await task.value
        #expect(ContinuousClock.now - began < .seconds(2))
        #expect(core.state == .failed(.engine("the video can't be decoded")))
        #expect(clock.rate == 0)
    }

    @Test func resetReleasesWaitingSeeks() async {
        let task = Task { await core.seek(SeekRequest(target: 40, reason: .user)) }
        await Task.yield()
        core.reset()
        await task.value
        #expect(core.state == .idle)
        #expect(core.currentTime == 0)
        #expect(!core.isActive)
    }
}

@Suite struct PipelineStateTests {
    static func item(start: TimeInterval, seconds: TimeInterval = 1, bytes: Int = 1000, generation: Int = 0) -> PipelineItem {
        var buffer: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
                             formatDescription: nil, sampleCount: 0, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                             sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer)
        return PipelineItem(buffer: buffer!, start: start, end: start + seconds, bytes: bytes, hidden: false, generation: generation)
    }

    @Test func aSeekClearsTheQueuesAndTheNextWorkIsTheSeek() {
        var state = PipelineState()
        state.hasVideo = true
        state.append(video: Self.item(start: 0), decodeTime: 0)
        let generation = state.beginSeek(to: 30)
        #expect(state.videoQueue.isEmpty && state.queuedBytes == 0)
        #expect(state.status().bufferedUntil == 30)
        #expect(state.takeWork() == .seek(30, generation: generation))
        #expect(state.seeking)
        state.finishSeek(to: 30, generation: generation)
        guard case let .read(context) = state.takeWork() else { Issue.record("expected a read"); return }
        #expect(context.displayFrom == 30 && context.audioFrom == 30)
    }

    @Test func fullWhenEveryActiveQueueHoldsItsTarget() {
        var state = PipelineState()
        state.hasVideo = true
        state.activeAudio = 1
        state.append(video: Self.item(start: 0, seconds: 6), decodeTime: 0)
        #expect(!state.queuesFull, "audio is still expected")
        state.append(audio: [Self.item(start: 0, seconds: 6)])
        #expect(state.queuesFull)
        #expect(state.demuxIsIdle)
    }

    @Test func audioFarBehindTheVideoNoLongerHoldsBuffering() {
        var state = PipelineState()
        state.hasVideo = true
        state.activeAudio = 1
        state.append(audio: [Self.item(start: 0, seconds: 1)])
        state.append(video: Self.item(start: 0, seconds: 10), decodeTime: 0)
        #expect(!state.audioIsExpected, "a track that ended early must not stall playback")
        #expect(state.status().bufferedUntil == 10)
    }

    @Test func anAudioRestartDuringASeekWaitsForTheSeek() {
        var state = PipelineState()
        _ = state.beginSeek(to: 20)
        state.restartAudio(2, delay: 0, at: 21)
        #expect(state.pendingAudioResync == nil, "the seek's own read starts the new audio")
        #expect(state.activeAudio == 2)
        _ = state.takeWork()
        state.finishSeek(to: 20, generation: state.generation)
        state.restartAudio(3, delay: 0, at: 25)
        #expect(state.pendingAudioResync == 25)
    }

    @Test func stalePacketsAreRejectedAfterASeek() {
        var state = PipelineState()
        guard case let .read(context) = state.takeWork() else { Issue.record("expected a read"); return }
        #expect(state.accepts(context))
        _ = state.beginSeek(to: 5)
        #expect(!state.accepts(context))
    }

    @Test func theVideoFeedDrainsOncePerGenerationAtTheEnd() {
        var state = PipelineState()
        state.endOfFile = true
        guard case let .drain(generation) = state.takeVideo(drained: nil) else { Issue.record("expected a drain"); return }
        guard case .idle = state.takeVideo(drained: generation) else { Issue.record("expected idle"); return }
    }
}
