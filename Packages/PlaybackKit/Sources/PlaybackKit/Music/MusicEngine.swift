import AVFoundation
import CoreMedia
import Foundation
import MediaCore
import os

/// Music playback (M9): gapless, lossless, any format FFmpeg reads. One audio renderer on one
/// clock (`AVSampleBufferRenderSynchronizer`); `MusicPipeline` lays the tracks end to end on it.
/// This side drives the clock (play, pause, buffering when the network falls behind), and watches
/// it cross from one track's segment into the next (`trackStarted`).
@MainActor
public final class MusicEngine: MusicOutput {
    public private(set) var state: PlayerState = .idle
    public private(set) var currentTrackID: String?
    public let events: AsyncStream<MusicEvent>

    private let renderer = AVSampleBufferAudioRenderer()
    private let playbackClock: PlaybackClock
    private(set) var pipeline: MusicPipeline!
    private let continuation: AsyncStream<MusicEvent>.Continuation
    private let sampleRate: (any OutputSampleRateControl)?
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "PlaybackKit.Music")

    private var wantsToPlay = false
    private var generation = 0
    /// The track loaded last and the one set after it, to start again on a seek.
    private var current: MusicTrack?
    private var next: MusicTrack?
    /// The segment of the current track, as last read.
    private var segment: MusicPipeline.Segment?
    /// Where the clock was put at the last load (the current track's position until it moves).
    private var loadedAt: TimeInterval = 0
    private var buffering = false
    private var tick: Task<Void, Never>?
    /// A next track that couldn't replace the old one in the renderer: cut over to it at this time.
    private var pendingCut: (at: TimeInterval, track: MusicTrack?)?

    /// Below this much audio ahead of the clock while the feed waits on the network, the clock
    /// waits too (buffering)… The renderer itself lets its queue run low between requests (it
    /// takes about 1.2 s and asks for more in bursts), so a low queue alone is no stall.
    static let underrun: TimeInterval = 0.12
    /// …until this much is fed again.
    static let resumeAhead: TimeInterval = 1.0

    /// - Parameters:
    ///   - muted: tests play without sound.
    ///   - sampleRate: sets the output to each track's rate (nil: leave it).
    public init(muted: Bool = false, sampleRate: (any OutputSampleRateControl)? = SystemOutputSampleRate.shared) {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        self.sampleRate = sampleRate
        renderer.isMuted = muted
        let playbackClock = PlaybackClock(renderers: [renderer])
        self.playbackClock = playbackClock
        pipeline = MusicPipeline(renderer: renderer, clockTime: { playbackClock.time }) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    // MARK: MusicOutput

    public var currentTime: TimeInterval {
        guard state != .idle else { return 0 }
        guard let segment, state != .loading else { return loadedAt }
        let now = clock
        guard now.isFinite else { return loadedAt }
        let local = now - segment.origin
        return max(0, segment.end.map { min(local, $0 - segment.origin) } ?? local)
    }

    public var duration: TimeInterval? {
        segment?.duration ?? current?.duration
    }

    public var format: MusicFormat? { segment?.format }

    public func load(_ track: MusicTrack, startAt: TimeInterval, play: Bool) {
        // A new start: what followed the old track no longer does (the caller sets the next again).
        next = nil
        restart(track, at: startAt, play: play)
    }

    /// Starts `track` at `startAt`, keeping the next track (a seek).
    private func restart(_ track: MusicTrack, at startAt: TimeInterval, play: Bool) {
        wantsToPlay = play
        current = track
        currentTrackID = track.id
        segment = nil
        buffering = false
        pendingCut = nil
        loadedAt = max(0, startAt)
        playbackClock.hold(at: loadedAt)
        generation = pipeline.start(track, at: loadedAt, next: next)
        setState(.loading)
        startTicking()
        Task { await PlaybackAudioSession.activateForMusic() }
    }

    public func setNext(_ track: MusicTrack?) {
        next = track
        guard state != .idle, state != .ended else { return }
        switch pipeline.setNext(track, after: currentTrackID) {
        case .accepted:
            break
        case let .alreadyStarted(boundary):
            let generation = generation
            pipeline.replaceNext(track, from: boundary) { flushed in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation, !flushed else { return }
                    // Too close to drop: switch at the boundary instead (rare: a queue change in
                    // the last moment of a track).
                    self.pendingCut = (boundary, track)
                }
            }
        }
    }

    public func play() {
        wantsToPlay = true
        switch state {
        case .paused:
            startClock()
            // A video may have set the audio session up for itself meanwhile.
            Task { await PlaybackAudioSession.activateForMusic() }
        case .ended:
            if let current { restart(current, at: 0, play: true) }
        default:
            break
        }
    }

    public func pause() {
        wantsToPlay = false
        switch state {
        case .playing, .buffering:
            playbackClock.hold(at: clock)
            buffering = false
            setState(.paused)
        default:
            break
        }
    }

    public func seek(to time: TimeInterval) {
        guard let current, state != .idle else { return }
        // The segment's track, which may be the next one since `current` was loaded.
        let playing = segmentTrack ?? current
        let target = duration.map { min(max(0, time), max(0, $0 - 0.05)) } ?? max(0, time)
        restart(playing, at: target, play: wantsToPlay)
    }

    public func stop() {
        tick?.cancel()
        tick = nil
        pipeline.stop()
        playbackClock.hold(at: 0)
        current = nil
        next = nil
        segment = nil
        currentTrackID = nil
        wantsToPlay = false
        pendingCut = nil
        sampleRate?.restore()
        setState(.idle)
    }

    // MARK: Clock

    private var clock: TimeInterval { playbackClock.time }

    private func startClock() {
        let now = clock.isFinite ? clock : loadedAt
        playbackClock.run(at: now, rate: 1)
        setState(.playing)
    }

    private func handle(_ event: MusicPipeline.Event) {
        switch event {
        case let .prerolled(generation):
            guard generation == self.generation, state == .loading else { return }
            let snapshot = pipeline.snapshot()
            if let first = snapshot.segments.first {
                adopt(first)
                sampleRate?.match(Double(first.format.sampleRate))
            }
            if snapshot.segments.isEmpty, snapshot.waitingForNext {
                // Nothing in the queue could be opened.
                return setState(.ended)
            }
            if wantsToPlay { startClock() } else { setState(.paused) }
        case let .trackFailed(id, error, generation):
            guard generation == self.generation else { return }
            continuation.yield(.trackFailed(id: id, error))
        }
    }

    /// The current track is now `segment`'s.
    private func adopt(_ segment: MusicPipeline.Segment) {
        self.segment = segment
        guard currentTrackID != segment.trackID || current?.id != segment.trackID else { return }
        if next?.id == segment.trackID {
            current = next
            next = nil
        }
        currentTrackID = segment.trackID
        continuation.yield(.trackStarted(id: segment.trackID))
    }

    private var segmentTrack: MusicTrack? {
        guard let id = segment?.trackID else { return nil }
        return current?.id == id ? current : next?.id == id ? next : nil
    }

    private func startTicking() {
        guard tick == nil else { return }
        tick = Task { [weak self] in
            while !Task.isCancelled {
                self?.update()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Ten times a second: which track the clock is in, running dry, the end.
    private func update() {
        guard state != .idle, state != .loading else { return }
        let snapshot = pipeline.snapshot()
        guard snapshot.generation == generation else { return }
        let now = clock
        guard now.isFinite else { return }

        if let cut = pendingCut, now >= cut.at - 0.02 {
            pendingCut = nil
            if let track = cut.track {
                load(track, startAt: 0, play: wantsToPlay)
                continuation.yield(.trackStarted(id: track.id))
                return
            }
            return finish()
        }
        if let playing = snapshot.segments.last(where: { $0.start <= now + 0.001 }) {
            if playing.trackID != segment?.trackID || playing.origin != segment?.origin {
                let changedRate = segment.map { $0.format.sampleRate != playing.format.sampleRate } ?? true
                if playing.trackID != segment?.trackID { segment = nil }
                adopt(playing)
                if changedRate { sampleRate?.match(Double(playing.format.sampleRate)) }
            } else {
                segment = playing   // its end may have become known
            }
        }

        let ahead = snapshot.fedEnd - now
        switch state {
        case .playing:
            if snapshot.waitingForNext, ahead <= 0.005 {
                finish()
            } else if !snapshot.waitingForNext, snapshot.reading, ahead < Self.underrun {
                playbackClock.hold(at: clock)
                buffering = true
                setState(.buffering)
            }
        case .buffering:
            if snapshot.waitingForNext || !snapshot.reading || ahead >= Self.resumeAhead {
                buffering = false
                if wantsToPlay { startClock() } else { setState(.paused) }
            }
        default:
            break
        }
    }

    private func finish() {
        playbackClock.hold(at: clock)
        wantsToPlay = false
        sampleRate?.restore()
        setState(.ended)
    }

    private func setState(_ new: PlayerState) {
        guard new != state else { return }
        state = new
        continuation.yield(.state(new))
    }
}
