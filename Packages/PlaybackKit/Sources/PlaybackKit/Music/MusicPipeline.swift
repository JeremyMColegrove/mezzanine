import AVFoundation
import CoreMedia
import Foundation
import MediaCore
import os

/// The music engine below the main actor: decodes the current track, then the next, into one
/// `AVSampleBufferAudioRenderer`, on one timeline.
///
/// **Gapless:** every buffer is re-stamped from a running count of the samples before it
/// (`origin + samples ÷ rate`), not from the file's timestamps, so the next track's first sample
/// sits exactly where the last one's final sample ends: nothing lost, nothing added, no rounding
/// creeping in. The renderer is fed at most `lead` seconds ahead of the clock (it decodes on
/// demand, on `queue`, when the renderer asks), and the next file is opened in advance on
/// `openQueue`, so the join waits for nothing.
///
/// **One download at a time:** the next track opens early but downloads only what opening needs
/// until the current file is all here, so the current one has the whole connection.
///
/// Thread use: the feed state is confined to `queue`; `shared` (under `lock`) is what the main
/// actor reads and sets.
final class MusicPipeline: @unchecked Sendable {
    /// Where one track lies on the clock.
    struct Segment: Sendable, Equatable {
        let trackID: String
        /// The clock time of the track's own time 0 (its local time is clock − origin).
        let origin: TimeInterval
        /// The clock time where its audio starts (the origin, or later after a seek into it).
        let start: TimeInterval
        /// Set once the whole track has been fed.
        var end: TimeInterval?
        let format: MusicFormat
        let duration: TimeInterval?
    }

    struct Snapshot: Sendable {
        var generation: Int
        var segments: [Segment]
        /// The clock time up to which audio has gone to the renderer.
        var fedEnd: TimeInterval
        /// Every known track has been fed: nothing more comes until a next track is set.
        var waitingForNext: Bool
        /// Enough is fed to start the clock (or all there is).
        var prerolled: Bool
        /// The feed is waiting on a read (the network): with little fed ahead, playback must wait.
        var reading: Bool
        /// The track being fed downloads fast enough that playing on won't catch up with it
        /// (`TrackReader.downloadKeepsUp`): starting or resuming the clock waits for this.
        var downloadKeepsUp: Bool
    }

    enum Event: Sendable {
        case prerolled(generation: Int)
        case trackFailed(id: String, PlaybackError, generation: Int)
    }

    /// A change of next track after the feed has begun the old one.
    enum NextOutcome: Equatable {
        case accepted
        /// The old next is fed from `boundary` on; it must be cut out (`replaceNext`).
        case alreadyStarted(boundary: TimeInterval)
    }

    /// Timestamps in 1/28,224,000 s: every common sample rate (8 kHz to 384 kHz in the 44.1 and 48
    /// kHz families) is a whole number of these.
    static let timescale: CMTimeScale = 28_224_000
    /// Decoded audio kept ahead of the clock. Network files are downloaded further ahead on disk
    /// (`ReadAheadCache`), so this only needs to cover decoding.
    static let lead: TimeInterval = 2.5
    /// Fed audio needed before the clock starts.
    static let prerollDuration: TimeInterval = 0.5

    let renderer: AVSampleBufferAudioRenderer
    private let clockTime: @Sendable () -> TimeInterval
    private let send: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "app.mezzanine.music.feed", qos: .userInitiated)
    private let openQueue = DispatchQueue(label: "app.mezzanine.music.open", qos: .utility)
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "PlaybackKit.Music")

    // MARK: Shared (under `lock`)

    private let lock = NSLock()
    private var generation = 0
    private var segments: [Segment] = []
    private var fedEnd: TimeInterval = 0
    private var waitingForNext = false
    private var prerolled = false
    private var next: MusicTrack?
    private var prepared: TrackReader?
    private var interrupt = InterruptFlag()
    private var replacing = false
    private var reading = false
    /// The feed's reader (the last one, between tracks), for its download.
    private var downloading: TrackReader?

    // MARK: Feed (on `queue`)

    private var activeGeneration = -1
    private var reader: TrackReader?
    /// The clock time of the reader's first output sample, and the samples out since.
    private var readerBase: TimeInterval = 0
    private var readerSamples: Int64 = 0
    private var readerRate: Double = 0
    private var seekFrom: TimeInterval?
    /// Where this generation's audio starts (for the preroll amount).
    private var generationStart: TimeInterval = 0
    private var retryScheduled = false

    /// Tests: every buffer as it goes to the renderer.
    var onEnqueue: (@Sendable (CMSampleBuffer, _ trackID: String) -> Void)?

    init(renderer: AVSampleBufferAudioRenderer, clockTime: @escaping @Sendable () -> TimeInterval,
         send: @escaping @Sendable (Event) -> Void) {
        self.renderer = renderer
        self.clockTime = clockTime
        self.send = send
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
    }

    deinit {
        renderer.stopRequestingMediaData()
    }

    // MARK: Control (main actor)

    func snapshot() -> Snapshot {
        lock.withLock {
            releaseNextDownload()
            return Snapshot(generation: generation, segments: segments, fedEnd: fedEnd, waitingForNext: waitingForNext,
                            prerolled: prerolled, reading: reading, downloadKeepsUp: downloading?.downloadKeepsUp ?? true)
        }
    }

    /// Drops everything and starts `track` at `time` (which is also the clock time it plays at),
    /// with `next` after it. Returns the new generation.
    @discardableResult
    func start(_ track: MusicTrack, at time: TimeInterval, next: MusicTrack?) -> Int {
        let (generation, interrupt, stale) = lock.withLock { () -> (Int, InterruptFlag, TrackReader?) in
            self.interrupt.stop()
            self.generation += 1
            segments = []
            fedEnd = time
            waitingForNext = false
            prerolled = false
            replacing = false
            self.next = next
            let stale = prepared
            prepared = nil
            downloading = nil
            self.interrupt = InterruptFlag()
            return (self.generation, self.interrupt, stale)
        }
        stale?.close()
        queue.async { [self] in begin(track, at: time, generation: generation, interrupt: interrupt) }
        if let next { prepare(next, generation: generation, interrupt: interrupt) }
        return generation
    }

    /// Sets what follows `playingID`. When the feed has already moved on to another track after
    /// it, returns where that one begins: the caller cuts it out with `replaceNext`.
    func setNext(_ track: MusicTrack?, after playingID: String?) -> NextOutcome {
        let (outcome, kick, prepareWith, stale) = lock.withLock { () -> (NextOutcome, Bool, (Int, InterruptFlag)?, TrackReader?) in
            if let playing = segments.lastIndex(where: { $0.trackID == playingID }), playing + 1 < segments.count {
                let following = segments[playing + 1]
                return (following.trackID == track?.id ? .accepted : .alreadyStarted(boundary: following.origin), false, nil, nil)
            }
            guard next != track else { return (.accepted, false, nil, nil) }
            next = track
            var stale: TrackReader?
            if prepared?.track != track {
                stale = prepared
                prepared = nil
            }
            let kick = waitingForNext && track != nil
            return (.accepted, kick, track == nil ? nil : (generation, interrupt), stale)
        }
        stale?.close()
        if let track, let (generation, interrupt) = prepareWith { prepare(track, generation: generation, interrupt: interrupt) }
        if kick { queue.async { [self] in feed() } }
        return outcome
    }

    /// Cuts out the audio fed from `boundary` on (the old next track) and feeds `track` from there.
    /// `completion(false)`: the renderer couldn't drop it (the clock is too close); nothing changed.
    func replaceNext(_ track: MusicTrack?, from boundary: TimeInterval, completion: @escaping @Sendable (Bool) -> Void) {
        let (generation, stale) = lock.withLock { () -> (Int, TrackReader?) in
            replacing = true
            next = track
            let stale = prepared
            prepared = nil
            return (self.generation, stale)
        }
        stale?.close()
        queue.async { [self] in
            guard isCurrent(generation) else { return completion(false) }
            renderer.flush(fromSourceTime: CMTime(seconds: boundary, preferredTimescale: Self.timescale)) { [self] flushed in
                queue.async { [self] in
                    guard isCurrent(generation) else { return completion(false) }
                    if flushed {
                        reader?.close()
                        reader = nil
                        seekFrom = nil
                        lock.withLock {
                            segments.removeAll { $0.origin >= boundary - 1e-6 }
                            if let last = segments.indices.last { segments[last].end = boundary }
                            fedEnd = boundary
                            waitingForNext = false
                        }
                    }
                    lock.withLock { replacing = false }
                    completion(flushed)
                    feed()
                }
            }
        }
    }

    /// Stops feeding and empties the renderer.
    func stop() {
        let stale = lock.withLock { () -> TrackReader? in
            interrupt.stop()
            generation += 1
            segments = []
            next = nil
            let stale = prepared
            prepared = nil
            downloading = nil
            return stale
        }
        stale?.close()
        queue.async { [self] in
            reader?.close()
            reader = nil
            renderer.flush()
        }
    }

    // MARK: Feeding (on `queue`)

    private func isCurrent(_ generation: Int) -> Bool {
        lock.withLock { self.generation == generation }
    }

    private func begin(_ track: MusicTrack, at time: TimeInterval, generation: Int, interrupt: InterruptFlag) {
        guard isCurrent(generation) else { return }
        reader?.close()
        reader = nil
        renderer.flush()
        activeGeneration = generation
        generationStart = time
        do {
            let opened = try TrackReader(track: track, stopping: interrupt)
            try opened.seek(to: time)
            guard isCurrent(generation) else { return opened.close() }
            install(opened, origin: 0, start: time, seekFrom: time > 0 ? time : nil)
        } catch {
            guard isCurrent(generation) else { return }
            fail(track.id, error, generation: generation)
            // The next track (if any) starts where this one would have.
            lock.withLock { fedEnd = time }
        }
        feed()
    }

    private func install(_ opened: TrackReader, origin: TimeInterval, start: TimeInterval, seekFrom: TimeInterval?) {
        reader = opened
        readerBase = start
        readerSamples = 0
        readerRate = Double(opened.format.sampleRate)
        self.seekFrom = seekFrom
        let segment = Segment(trackID: opened.track.id, origin: origin, start: start, end: nil,
                              format: opened.format, duration: opened.duration)
        // A prepared next track's download was held: now it is the one to download.
        opened.holdDownload(false)
        lock.withLock {
            segments.append(segment)
            downloading = opened
        }
    }

    private func feed() {
        while true {
            let (generation, fed, held) = lock.withLock { (self.generation, fedEnd, replacing) }
            guard generation == activeGeneration, !held else { return }
            // Between tracks, move on (or note the end) whether or not the renderer wants more:
            // a full renderer behind a stopped clock would never ask again.
            guard let reader else {
                if takeNext(generation: generation) { continue }
                return
            }
            guard renderer.isReadyForMoreMediaData else { return }
            let now = clockTime()
            if now.isFinite, fed - max(now, generationStart) > Self.lead {
                return retryLater()
            }
            do {
                lock.withLock { reading = true }
                defer { lock.withLock { reading = false } }
                guard let buffers = try reader.read(from: seekFrom) else {
                    finishTrack()
                    continue
                }
                for buffer in buffers { enqueue(buffer, generation: generation) }
            } catch {
                if reader.interrupt.isStopped || !isCurrent(generation) { return }
                fail(reader.track.id, error, generation: generation)
                finishTrack()
            }
        }
    }

    /// Ahead of the clock by `lead`: look again shortly (the renderer may not ask while it's still ready).
    private func retryLater() {
        guard !retryScheduled else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            retryScheduled = false
            feed()
        }
    }

    private func enqueue(_ buffer: CMSampleBuffer, generation: Int) {
        let frames = CMSampleBufferGetNumSamples(buffer)
        guard frames > 0 else { return }
        let rate = Self.sampleRate(of: buffer) ?? readerRate
        if rate != readerRate {
            // A rate change inside the file: carry on from where the audio got to.
            readerBase = currentEnd
            readerSamples = 0
            readerRate = rate
        }
        let start = currentEnd
        readerSamples += Int64(frames)
        let end = currentEnd
        guard let retimed = Self.retimed(buffer, at: start, rate: rate) else { return }
        renderer.enqueue(retimed)
        if let onEnqueue, let id = reader?.track.id { onEnqueue(retimed, id) }
        let nowPrerolled = lock.withLock { () -> Bool in
            fedEnd = end
            guard !prerolled, end - generationStart >= Self.prerollDuration else { return false }
            prerolled = true
            return true
        }
        if nowPrerolled { send(.prerolled(generation: generation)) }
    }

    /// The clock time just after the last sample fed from the reader.
    private var currentEnd: TimeInterval {
        readerRate > 0 ? readerBase + Double(readerSamples) / readerRate : readerBase
    }

    private func finishTrack() {
        let end = currentEnd
        reader?.close()
        reader = nil
        seekFrom = nil
        lock.withLock {
            if let last = segments.indices.last, segments[last].end == nil { segments[last].end = end }
            fedEnd = max(fedEnd, end)
        }
    }

    /// Opens the next track (the prepared reader if it is the same one) and carries on with it at
    /// the end of what was fed. False when there is none: the feed waits for `setNext`.
    private func takeNext(generation: Int) -> Bool {
        let taken = lock.withLock { () -> (MusicTrack, TrackReader?, TimeInterval, InterruptFlag)? in
            guard let track = next else {
                waitingForNext = true
                let first = !prerolled
                prerolled = true
                if first { send(.prerolled(generation: generation)) }
                return nil
            }
            next = nil
            waitingForNext = false
            let reader = prepared
            prepared = nil
            return (track, reader, fedEnd, interrupt)
        }
        guard let (track, ready, at, interrupt) = taken else { return false }
        let opened: TrackReader
        if let ready, ready.track == track {
            opened = ready
        } else {
            ready?.close()
            do {
                opened = try TrackReader(track: track, stopping: interrupt)
            } catch {
                if isCurrent(generation) { fail(track.id, error, generation: generation) }
                return isCurrent(generation)
            }
        }
        guard isCurrent(generation) else {
            opened.close()
            return false
        }
        install(opened, origin: at, start: at, seekFrom: nil)
        return true
    }

    /// Opens `track` ahead of time, so the join to it waits for no network. Its download is held
    /// until the current track's is done (`releaseNextDownload`).
    private func prepare(_ track: MusicTrack, generation: Int, interrupt: InterruptFlag) {
        openQueue.async { [self] in
            let opened = try? TrackReader(track: track, stopping: interrupt, holdingDownload: true)
            let kept = lock.withLock { () -> Bool in
                guard let opened, self.generation == generation, next == track, prepared == nil else { return false }
                prepared = opened
                releaseNextDownload()
                return true
            }
            if !kept { opened?.close() }
        }
    }

    /// With `lock` held: once the current file is all here, the prepared next track downloads.
    /// Checked whenever the engine takes a snapshot (ten times a second) and as one is prepared.
    private func releaseNextDownload() {
        guard let prepared, let downloading, downloading.isDownloaded else { return }
        prepared.holdDownload(false)
    }

    private func fail(_ trackID: String, _ error: Error, generation: Int) {
        let reason = error as? PlaybackError ?? .engine(String(describing: error))
        Self.logger.error("Track couldn't play: \(String(describing: reason), privacy: .public)")
        send(.trackFailed(id: trackID, reason, generation: generation))
    }

    // MARK: Buffers

    static func sampleRate(of buffer: CMSampleBuffer) -> Double? {
        guard let format = CMSampleBufferGetFormatDescription(buffer),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mSampleRate > 0 else { return nil }
        return description.mSampleRate
    }

    /// The same samples, stamped at `start` on the timeline.
    static func retimed(_ buffer: CMSampleBuffer, at start: TimeInterval, rate: Double) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate.rounded())),
                                        presentationTimeStamp: CMTime(value: CMTimeValue((start * Double(timescale)).rounded()), timescale: timescale),
                                        decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: buffer, sampleTimingEntryCount: 1,
                                                    sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr else { return nil }
        return copy
    }
}
