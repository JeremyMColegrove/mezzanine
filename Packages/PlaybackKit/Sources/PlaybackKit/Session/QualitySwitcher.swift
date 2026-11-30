import Foundation
import MediaCore
import Observation
import os

/// A stream opened paused, ready to take over from the session's player (a seamless switch).
struct StandbyStream {
    let quality: StreamQuality
    let player: any PlayerAdapter
    /// The original: the plan it was opened with; nil for a conversion.
    let plan: PlaybackPlan?
    /// A conversion: the server's, to stop once it's replaced.
    let transcode: PlaybackSource?
    /// The stream's playback session, for progress reports.
    let playSessionID: String?
    /// Its events since it opened, held back until it takes over.
    let events: StandbyEvents
}

/// A standby player's events, read from the moment it opens so that the backlog (its loading, its
/// seeks to the switch point) is gone by the time it takes over: replayed then, `.loading` would
/// flash the spinner and the seeks would move the timeline. Dropped until `isLive`.
@MainActor
final class StandbyEvents {
    var isLive = false
    var task: Task<Void, Never>?
    /// Events dropped so far (for tests: the backlog is gone).
    var dropped = 0
}

/// What `QualitySwitcher` needs from the session: its player, and opening and installing streams.
/// The switcher decides when and to what; the session knows how.
@MainActor
protocol QualitySwitchHost: AnyObject {
    var player: (any PlayerAdapter)? { get }
    /// Original, then the conversions below the file's bitrate.
    var qualityChoices: [StreamQuality] { get }
    /// The file's bitrate in kbps, when known.
    var fileBitrate: Int? { get }
    /// Reopens the current file at `quality` from `position` with the current tracks, makes it the
    /// player and plays it. The current player plays until then, and on any failure plays on.
    /// Returns how long opening took (seconds), before getting in step with the playing stream.
    @discardableResult
    func reopen(at quality: StreamQuality, from position: TimeInterval) async throws -> TimeInterval
    /// Restarts playback where it is at `quality`, like a seek: the current stream pauses and the
    /// spinner shows while the new one opens there, then it plays on. On any failure the current
    /// stream carries on from where it paused.
    func restart(at quality: StreamQuality) async throws
    /// Opens `quality` paused at `position` on a new player that isn't the session's yet, with the
    /// current tracks. `created` gets that player as soon as it exists (to show its layer under the
    /// current one). Cleans up after itself when it throws, cancellation included.
    func openStandby(_ quality: StreamQuality, at position: TimeInterval,
                     created: (any PlayerAdapter) -> Void) async throws -> StandbyStream
    /// Makes `standby` the session's player (playing it if `play`); the current one stops.
    func install(_ standby: StandbyStream, play: Bool)
    /// Stops a standby that won't be used, and its conversion.
    func discard(_ standby: StandbyStream)
}

/// How long opening a new stream has been taking, the server's conversions and the original apart
/// (a conversion waits for the server to start converting: 5.8 s on the owner's server). A switch
/// at once opens the new stream this far ahead, where playback will have got to when it is ready,
/// so it takes over without chasing the playing stream (in a conversion, each seek ahead waits
/// for the server to convert that far).
struct OpenTimes {
    private(set) var conversion: TimeInterval = 6
    private(set) var original: TimeInterval = 3
    static let range: ClosedRange<TimeInterval> = 0.5...20

    func expected(for quality: StreamQuality) -> TimeInterval {
        quality.isOriginal ? original : conversion
    }

    /// A measured opening, weighed equally with what came before.
    mutating func record(_ seconds: TimeInterval, for quality: StreamQuality) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let mixed = min(Self.range.upperBound, max(Self.range.lowerBound, (expected(for: quality) + seconds) / 2))
        if quality.isOriginal { original = mixed } else { conversion = mixed }
    }
}

/// Which stream the session plays: the original or one of the server's conversions.
///
/// - By hand: `select` restarts playback right where it is on the chosen stream, like a seek:
///   playback stops, the spinner shows, and the new stream plays once it is ready. Nothing of the
///   old stream's buffer is played out, and anything Auto prepared is dropped. Only Auto switches
///   in the background.
/// - Repeated stalls (`StallDetector`) offer a lower quality (`suggestedQuality`), or in Auto step down.
/// - Auto (`AutoQuality`) samples the player every second and switches by itself: seamlessly when
///   the buffer is long enough (a second player opens paused ahead and takes over at that point),
///   otherwise at once, the new stream opening where playback will be once it is open
///   (`OpenTimes`) and taking over in step when playback gets there.
///
/// Reopens run one at a time (`run`); a new one cancels the one under way and waits for it to
/// clean up.
///
/// Buffering follows the priority, high quality without stalls: the original (or a quality chosen
/// by hand) buffers as deep as the engine likes, to fill up while the network is good. A stream
/// Auto lowered buffers only `reactiveBuffer` ahead, so the player keeps downloading and the speed
/// it measures stays current, and Auto climbs back as soon as the connection recovers.
@MainActor
@Observable
final class QualitySwitcher {
    /// Original (direct play) or the server's conversion the user or a step-down chose.
    private(set) var quality: StreamQuality = .original
    /// Offered after repeated stalls: switch to this lower quality (not in Auto, which switches itself).
    private(set) var suggestedQuality: StreamQuality?
    /// Auto quality is on: the switcher picks the stream (`quality` is what it picked).
    private(set) var isAuto = false
    /// The stream being prepared for a seamless switch: loaded paused at the switch point, its
    /// layer shown under the current one. Becomes the player when playback reaches that point.
    private(set) var standbyPlayer: (any PlayerAdapter)?
    /// A quality chosen by hand that is still opening.
    private(set) var switchingTo: StreamQuality?

    @ObservationIgnored weak var host: (any QualitySwitchHost)?
    @ObservationIgnored private let now: @MainActor () -> TimeInterval

    // Stalls
    @ObservationIgnored private var stalls = StallDetector()
    @ObservationIgnored private var stallWatch: Task<Void, Never>?
    /// Last state seen, to tell a stall (playing → buffering) from opening or seeking.
    @ObservationIgnored private var previousState: PlayerState = .idle

    // Auto
    @ObservationIgnored private var auto = AutoQuality()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lastSeekAt: TimeInterval = -.infinity
    /// How long opening has been taking, for where a switch at once opens.
    @ObservationIgnored private(set) var openTimes = OpenTimes()

    // Reopening
    /// The reopen under way (`run`, `begin`): only one at a time.
    @ObservationIgnored private var switchTask: Task<Void, any Error>?
    @ObservationIgnored private var switchID = 0

    // Seamless switching
    private struct PendingSwitch {
        let standby: StandbyStream
        var switchAt: TimeInterval
    }
    @ObservationIgnored private var pending: PendingSwitch?
    @ObservationIgnored private var preparing: Task<Void, any Error>?
    /// The quality `preparing` opens.
    @ObservationIgnored private var preparingQuality: StreamQuality?
    /// Bumped by every preparation, so a cancelled one can't touch the state of a newer one.
    @ObservationIgnored private var preparationID = 0
    @ObservationIgnored private var handover: Task<Void, Never>?
    /// The new stream is playing underneath, getting in step (`handOver`).
    @ObservationIgnored private var isHandingOver = false

    /// After a seek the buffer is empty by design: Auto doesn't judge it for this long.
    static let seekGrace: TimeInterval = 10
    /// A switch inside the buffer needs at least this long to open the new stream (a Plex
    /// conversion took 5.8 s to open on the owner's server, 2026-11-28).
    static let minimumSeamlessLead: TimeInterval = 10
    static let maximumSeamlessLead: TimeInterval = 20
    /// Buffer kept in hand beyond the seamless lead, for the handover itself.
    static let seamlessMargin: TimeInterval = 3
    /// How far ahead a stream Auto lowered buffers: enough to ride out a dip and to switch up
    /// seamlessly (`minimumSeamlessLead` + `seamlessMargin`, and `AutoQuality.upBuffer`), short
    /// enough that downloading never stops for long.
    static let reactiveBuffer: TimeInterval = 20
    /// How far ahead of the playing stream a stream that opened late meets it: room for the seek.
    static let catchUpLead: TimeInterval = 2
    /// Seeks before giving up and taking the stream where it landed (a short jump back).
    static let catchUpAttempts = 4
    /// Longest spent seeking to meet the playing stream: no further try starts after this. A
    /// conversion's seek ahead waits for the server, and each try aimed further ahead, so a chase
    /// left alone delayed a switch chosen by hand by 20-40 s on Apple TV.
    static let catchUpBudget: TimeInterval = 3
    /// Added to the expected opening time when a switch at once opens ahead (`openTimes`).
    static let openMargin: TimeInterval = 1
    /// Left in the playing stream's buffer beyond where a switch at once opens.
    static let openBufferMargin: TimeInterval = 1

    private static let logger = Logger(subsystem: AppLog.subsystem, category: "PlaybackKit.Quality")

    init(now: @escaping @MainActor () -> TimeInterval) {
        self.now = now
    }

    // MARK: Lifecycle

    /// A new file: back to the original, nothing under way.
    func reset(auto isAuto: Bool) {
        cancelSwitch()
        cancelPending()
        stallWatch?.cancel()
        stalls.reset()
        previousState = .idle
        suggestedQuality = nil
        quality = .original
        self.isAuto = isAuto
        auto = AutoQuality()
        lastSeekAt = -.infinity
    }

    /// The session started straight on `quality` (`Preferences.startQuality`).
    func started(on quality: StreamQuality) {
        self.quality = quality
        auto.switched(at: now())
        applyForwardBuffer()
    }

    /// Starts sampling the player for Auto, once a second.
    func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.autoQualityTick()
            }
        }
    }

    func stop() {
        stallWatch?.cancel()
        ticker?.cancel()
        cancelSwitch()
        cancelPending()
    }

    // MARK: Choosing

    /// Plays `quality` from the current position; Auto turns off.
    func select(_ quality: StreamQuality) async throws {
        isAuto = false
        try await run { [weak self] in try await self?.switchByHand(to: quality) }
    }

    /// Auto on (from the current stream) or off (staying on the current stream).
    func setAuto(_ on: Bool) {
        isAuto = on
        suggestedQuality = nil
        auto.switched(at: now())
        // Off: whatever Auto prepared goes. On: so does a quality chosen by hand that's still to come.
        if switchingTo != nil {
            cancelSwitch()
            cancelPending()
        } else if !on {
            cancelPending()
        }
        applyForwardBuffer()
    }

    func dismissSuggestion() {
        suggestedQuality = nil
    }

    // MARK: Events

    func playerStateChanged(_ newState: PlayerState) {
        defer { previousState = newState }
        if newState == .buffering, pending != nil, let player = host?.player { scheduleHandover(at: player.currentTime) }
        if newState == .buffering, previousState == .playing { stalledBeforeSeamlessSwitch() }
        if newState == .buffering, previousState == .playing, quality != host?.qualityChoices.last {
            stalls.bufferingStarted(at: now())
            stallWatch?.cancel()
            // Just past the length that counts as a stall.
            let wait = stalls.minimumStall + 0.2
            stallWatch = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.checkStalls()
            }
        } else if previousState == .buffering, newState != .buffering {
            stallWatch?.cancel()
            if stalls.bufferingEnded(at: now()) { stallsCallForLowerQuality() }
        }
    }

    func timeChanged(_ time: TimeInterval) {
        if pending != nil { scheduleHandover(at: time) }
    }

    /// The position is about to move: a prepared switch no longer matches, and the empty buffer
    /// that follows is neither a stall nor a reason for Auto to step down. (A quality chosen by
    /// hand that is still opening starts from the seek's target: the session's restart sees to it.)
    func seekRequested(to time: TimeInterval) {
        stalls.seeked(at: now())
        lastSeekAt = now()
        cancelPending()
    }

    /// A handover due in the last second waits: it would start the new stream playing. One under
    /// way finishes, taking over paused.
    func paused() {
        guard !isHandingOver else { return }
        handover?.cancel()
        handover = nil
    }

    // MARK: Reopening, one at a time

    /// Runs one reopen (`work`) after cancelling any other one, and waits for it.
    func run(_ work: @escaping @MainActor () async throws -> Void) async throws {
        await settle()
        try await begin(work).value
        applyForwardBuffer()   // a reopen may have brought a new player
    }

    /// Cancels a reopen under way and waits until it has cleaned up, so the caller starts from a
    /// settled player.
    func settle() async {
        guard let running = switchTask else { return }
        cancelSwitch()
        _ = try? await running.value
    }

    /// For tests: waits until a reopen under way is done (or failed).
    func finishedSwitch() async { _ = try? await switchTask?.value }

    /// Starts a reopen at once, tracked in `switchTask` so Auto doesn't start another meanwhile.
    @discardableResult
    private func begin(_ work: @escaping @MainActor () async throws -> Void) -> Task<Void, any Error> {
        switchID += 1
        let id = switchID
        let task = Task { [weak self] in
            defer { if let self, self.switchID == id { self.switchTask = nil } }
            try await work()
        }
        switchTask = task
        return task
    }

    /// Cancels a reopen under way; it cleans up after itself (its player and conversion stop).
    private func cancelSwitch() {
        switchTask?.cancel()
        switchTask = nil
        switchID += 1
    }

    /// A quality chosen by hand: restarts right where playback is, like a seek (`QualitySwitchHost.restart`).
    /// A switch Auto prepared is dropped. Throws if it can't be opened, the current stream then
    /// carrying on from where it paused.
    private func switchByHand(to quality: StreamQuality) async throws {
        guard let host, host.player != nil else { return }
        Self.logger.info("Quality \(quality.id, privacy: .public) chosen: restarting here")
        cancelPending()
        suggestedQuality = nil
        stalls.reset()
        switchingTo = quality
        defer { if switchingTo == quality { switchingTo = nil } }
        try await host.restart(at: quality)
        self.quality = quality
    }

    /// Auto, at once: reopens at `quality` where playback will be once the new stream is open
    /// (`openLead`), and takes over in step when playback gets there.
    private func switchNow(to quality: StreamQuality) async throws {
        guard let host, let player = host.player else { return }
        cancelPending()
        suggestedQuality = nil
        stalls.reset()
        let opening = try await host.reopen(at: quality, from: player.currentTime + openLead(for: quality, on: player))
        openTimes.record(opening, for: quality)
        self.quality = quality
        applyForwardBuffer()
    }

    /// How far ahead of `player` a switch at once opens: where it will have got to by the time the
    /// new stream is open, within what it has buffered (it plays on meanwhile). None when it isn't
    /// playing, or its buffer is unknown.
    func openLead(for quality: StreamQuality, on player: any PlayerAdapter) -> TimeInterval {
        guard player.state == .playing, let buffered = player.bufferedAhead, buffered.isFinite else { return 0 }
        return max(0, min(openTimes.expected(for: quality) + Self.openMargin, buffered - Self.openBufferMargin))
    }

    /// Short while Auto has lowered the stream, the engine's own (deep) otherwise.
    private func applyForwardBuffer() {
        host?.player?.setForwardBuffer(isAuto && !quality.isOriginal ? Self.reactiveBuffer : nil)
    }

    // MARK: Stalls

    /// Counts a stall still going on. Internal so tests can drive it.
    func checkStalls() {
        if stalls.check(at: now()) { stallsCallForLowerQuality() }
    }

    private func stallsCallForLowerQuality() {
        guard let host else { return }
        guard isAuto else { return suggestStepDown() }
        guard switchTask == nil,
              let lower = auto.stalled(at: now(), current: quality, choices: host.qualityChoices,
                                       fileBitrate: host.fileBitrate, speed: host.player?.networkSpeed) else { return }
        begin { [weak self] in try await self?.switchNow(to: lower) }
    }

    /// The best lower quality, by the same rule Auto steps down by (`AutoQuality.lower`).
    private func suggestStepDown() {
        guard let host,
              let lower = auto.lower(than: quality, choices: host.qualityChoices, fileBitrate: host.fileBitrate,
                                     speed: host.player?.networkSpeed.flatMap { $0 > 0 ? $0 : nil }) else { return }
        suggestedQuality = lower
        Self.logger.info("Repeated stalls: offering \(lower.id, privacy: .public) kbps")
    }

    // MARK: Auto

    /// One second of Auto: sample the player, maybe start a switch. Internal for tests.
    func autoQualityTick() {
        guard isAuto, let host, let player = host.player, pending == nil, preparing == nil, switchTask == nil,
              now() - lastSeekAt >= Self.seekGrace else { return }
        let sample = AutoQuality.Sample(time: now(), isPlaying: player.state == .playing,
                                        bufferedAhead: player.bufferedAhead, networkSpeed: player.networkSpeed)
        guard case let .switchTo(target, urgent) = auto.decide(sample, current: quality, choices: host.qualityChoices,
                                                                fileBitrate: host.fileBitrate) else { return }
        let buffer = player.bufferedAhead ?? 0
        Self.logger.info("Auto quality: \(self.quality.id, privacy: .public) → \(target.id, privacy: .public) (buffer \(Int(buffer.isFinite ? buffer : 999)) s)")
        if urgent || buffer < Self.minimumSeamlessLead + Self.seamlessMargin {
            begin { [weak self] in try await self?.switchNow(to: target) }
        } else {
            prepareSeamlessSwitch(to: target, lead: min(Self.maximumSeamlessLead, buffer - Self.seamlessMargin))
        }
    }

    // MARK: Seamless switching

    /// For tests: waits until a seamless switch being prepared is ready (or failed).
    func preparedSwitch() async { _ = await preparing?.result }
    var pendingSwitchPoint: TimeInterval? { pending?.switchAt }
    /// For tests: the prepared standby's events.
    var pendingStandbyEvents: StandbyEvents? { pending?.standby.events }

    /// The playing stream ran dry while a seamless switch was on its way: still opening, or
    /// waiting for a point more than a second off (`scheduleHandover` takes one closer). Its
    /// read-ahead is held for the new stream, so left alone it stays starved and frozen (the
    /// first stall doesn't count as repeated, and Auto waits for the switch). The switch happens
    /// now instead, from where playback stopped; by hand (Auto off), the read-ahead is released.
    private func stalledBeforeSeamlessSwitch() {
        guard handover == nil,
              let target = pending?.standby.quality ?? (preparing != nil ? preparingQuality : nil) else { return }
        guard isAuto, switchTask == nil else {
            host?.player?.holdReadAhead(false)
            return
        }
        Self.logger.info("Ran dry before the seamless switch to \(target.id, privacy: .public): switching now")
        begin { [weak self] in try await self?.switchNow(to: target) }
    }

    /// Opens `quality` on a second player, paused `lead` seconds ahead; `scheduleHandover` swaps
    /// to it when playback gets there. The current stream keeps playing meanwhile, without reading
    /// ahead so the new one gets the bandwidth.
    ///
    /// Cancelled by `cancelPending`: after every wait it checks, and it only ever clears state that
    /// is still its own, so a newer preparation is never disturbed.
    func prepareSeamlessSwitch(to quality: StreamQuality, lead: TimeInterval) {
        prepare(quality, lead: lead)
    }

    /// The preparation itself (`preparing`), which throws if the stream can't be opened (Auto then
    /// waits before trying again).
    @discardableResult
    private func prepare(_ quality: StreamQuality, lead: TimeInterval) -> Task<Void, any Error> {
        guard let host, let player = host.player else { return Task {} }
        let switchAt = player.currentTime + max(Self.minimumSeamlessLead, lead)
        player.holdReadAhead(true)
        preparationID += 1
        preparingQuality = quality
        let id = preparationID
        let task = Task { [weak self] in
            guard let self else { return }
            let isCurrent = { !Task.isCancelled && self.preparationID == id }
            defer { if self.preparationID == id { self.preparing = nil } }
            var created: (any PlayerAdapter)?
            var standby: StandbyStream?
            do {
                let started = ContinuousClock.now
                let opened = try await host.openStandby(quality, at: switchAt) { player in
                    created = player
                    if isCurrent() { self.standbyPlayer = player }
                }
                standby = opened
                self.openTimes.record((ContinuousClock.now - started) / .seconds(1), for: quality)
                guard isCurrent(), self.standbyPlayer === opened.player, let current = host.player else {
                    throw CancellationError()
                }
                // Where it actually landed, which a keyframe seek may have moved.
                var at = opened.player.currentTime
                // Opening took longer than the lead: meet the playing stream ahead of where it is now.
                if current.currentTime > at - 0.5 {
                    at = try await Self.meetAhead(opened.player, of: current)
                    guard isCurrent() else { throw CancellationError() }
                }
                opened.player.setHandoverMuted(true)
                await opened.player.prepareToPlay()
                guard isCurrent() else { throw CancellationError() }
                self.pending = PendingSwitch(standby: opened, switchAt: at)
            } catch {
                if let standby { host.discard(standby) }
                if let created, self.standbyPlayer === created { self.standbyPlayer = nil }
                // Cancelled: `cancelPending` already released the read-ahead.
                guard self.preparationID == id, !Task.isCancelled else { throw error }
                Self.logger.error("Couldn't prepare \(quality.id, privacy: .public): \(String(describing: error), privacy: .public)")
                host.player?.holdReadAhead(false)
                self.auto.switched(at: self.now())   // wait before trying again
                throw error
            }
        }
        preparing = task
        return task
    }

    /// Seeks `next` (paused, opened late) ahead of `current`, which plays on meanwhile, and returns
    /// where it landed. A conversion's seek can take seconds (the server converts ahead to get
    /// there): each try aims further ahead by what the last one took, until it lands ahead.
    static func meetAhead(_ next: any PlayerAdapter, of current: any PlayerAdapter) async throws -> TimeInterval {
        var lead = catchUpLead
        let began = ContinuousClock.now
        for attempt in 1...catchUpAttempts {
            let target = current.preciseTime + lead
            let started = ContinuousClock.now
            await next.seek(to: target)
            try Task.checkCancellation()
            let took = (ContinuousClock.now - started) / .seconds(1)
            logger.info("Quality switch: new stream sought to \(target, format: .fixed(precision: 2)) s in \(took, format: .fixed(precision: 2)) s, landed at \(next.currentTime, format: .fixed(precision: 2)) s; playing stream at \(current.currentTime, format: .fixed(precision: 2)) s")
            guard current.state == .playing, current.preciseTime > next.currentTime - 0.05,
                  attempt < catchUpAttempts, ContinuousClock.now - began < .seconds(catchUpBudget) else { break }
            lead = took * 1.5 + catchUpLead
        }
        return next.currentTime
    }

    /// How close the new stream must be to the old one to take over: a quarter of a frame at
    /// 60 fps (12 ms, the old figure, is most of a frame there).
    static let inStep: TimeInterval = 0.004
    /// Catch-up rate per second of drift, and the most it moves from 1 (muted, so no pitch to hear).
    static let catchUpGain = 4.0
    static let maximumCatchUp = 0.2
    /// When the new stream can't change rate (passthrough audio), the old one, which is heard,
    /// is nudged instead: by little enough that the pitch-preserving stretch isn't noticed.
    static let maximumAudibleCatchUp = 0.05
    /// A drift this large isn't caught up by rate: the new stream takes over where it is.
    static let maximumCatchUpDrift: TimeInterval = 1
    /// Longest the new stream plays underneath before taking over, in step or not.
    static let handoverTimeout: TimeInterval = 2.5

    /// From a time event: in the last second before the switch point, starts the handover at the
    /// point itself (timed from the old stream's clock, not the next time event).
    ///
    /// The old stream, its read-ahead held, may run dry just before the point: buffering, it sends
    /// no time events, so a stall reports here too, and the new stream (which has the data) takes
    /// over at once.
    private func scheduleHandover(at time: TimeInterval) {
        guard let pending, handover == nil, let old = host?.player,
              old.state == .playing || old.state == .buffering else { return }
        let remaining = pending.switchAt - max(time, old.preciseTime)
        guard remaining <= 1 else { return }
        let wait = old.state == .playing ? remaining : 0
        handover = Task { [weak self] in
            if wait > 0.002 {
                try? await Task.sleep(until: .now + .seconds(wait), tolerance: .zero)
            }
            guard let self, !Task.isCancelled else { return }
            await self.handOver()
        }
    }

    /// The handover, as Netflix-style players do it: the new stream starts playing underneath the
    /// old one, muted, and is nudged into step with it (playing a little faster or slower). Only
    /// then does it take over, sound and picture in the same instant, so all that changes on
    /// screen is the quality. The old stream stays visible and audible throughout, so the start-up
    /// of the new one (AVPlayer's few frames to get going) is never seen.
    private func handOver() async {
        guard let pending, let host, let old = host.player else { return }
        let next = pending.standby.player
        let isCurrent = { [weak self] in !Task.isCancelled && self?.pending?.standby.player === next }
        guard old.state == .playing else {
            // The old stream stalled (or paused) short of the switch point: the new one goes back
            // to where it stopped, rather than taking over ahead of it and skipping what's between.
            isHandingOver = true
            let stoppedAt = old.preciseTime
            if next.currentTime - stoppedAt > Self.inStep {
                Self.logger.info("Quality handover: old stream stopped \(Int(((next.currentTime - stoppedAt) * 1000).rounded())) ms short of the point; meeting it there")
                await next.seek(to: stoppedAt)
                guard isCurrent() else { return }
            }
            return completeSwitch()
        }
        isHandingOver = true
        let drift = await Self.getInStep(next, with: old, isCurrent: isCurrent)
        guard isCurrent() else { return }
        Self.logHandover(drift)
        completeSwitch()
    }

    static func logHandover(_ drift: TimeInterval?) {
        if let drift {
            logger.info("Quality handover: \(Int((drift * 1000).rounded())) ms apart at the swap")
        } else {
            logger.info("Quality handover: the new stream never started; swapping anyway")
        }
    }

    /// Starts `next` (paused, loaded at about where `old` is) playing underneath `old`, muted, and
    /// nudges it into step: playing it a little faster or slower, or, when it can't change rate
    /// (passthrough audio), the old one instead. Returns how far apart they were last (nil: `next`
    /// never started), once in step, too far apart to catch up, `old` stopped playing, or after
    /// `handoverTimeout`. Both play at rate 1 again afterwards, except `next` while it is still
    /// muted (the caller sets 1 when it takes over).
    static func getInStep(_ next: any PlayerAdapter, with old: any PlayerAdapter,
                          isCurrent: () -> Bool) async -> TimeInterval? {
        next.setHandoverMuted(true)
        next.playImmediately()
        let deadline = ContinuousClock.now + .seconds(handoverTimeout)
        var drift: TimeInterval?
        var nudgingOld = false
        defer { if nudgingOld { _ = old.setCatchUpRate(1) } }
        while ContinuousClock.now < deadline {
            // Paused or stalled meanwhile: the new stream takes over now (it has the data).
            guard old.state == .playing else { break }
            if next.state == .playing {
                let offset = next.preciseTime - old.preciseTime
                drift = offset
                if abs(offset) <= inStep || abs(offset) > maximumCatchUpDrift { break }
                if !nudgingOld, next.setCatchUpRate(1 - max(-maximumCatchUp, min(maximumCatchUp, offset * catchUpGain))) {
                    // The new stream catches up.
                } else if old.setCatchUpRate(1 + max(-maximumAudibleCatchUp, min(maximumAudibleCatchUp, offset * catchUpGain))) {
                    nudgingOld = true
                } else {
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(5))
            guard isCurrent() else { break }
        }
        return drift
    }

    /// The standby takes over from the switch point (playing, unless the user paused).
    func completeSwitch() {
        guard let pending, let host, let old = host.player else { return }
        self.pending = nil
        handover?.cancel()
        handover = nil
        isHandingOver = false
        let standby = pending.standby
        host.install(standby, play: old.state != .paused)
        standbyPlayer = nil
        quality = standby.quality
        if switchingTo == standby.quality { switchingTo = nil }
        previousState = standby.player.state
        stalls.reset()
        applyForwardBuffer()
        Self.logger.info("Auto quality: now on \(self.quality.id, privacy: .public)")
    }

    /// Drops a seamless switch being prepared or waiting for its point.
    func cancelPending() {
        let hadSwitch = pending != nil || preparing != nil || standbyPlayer != nil
        preparing?.cancel()
        preparing = nil
        preparingQuality = nil
        handover?.cancel()
        handover = nil
        isHandingOver = false
        if let pending {
            host?.discard(pending.standby)
        } else {
            standbyPlayer?.stop()
        }
        if hadSwitch { host?.player?.holdReadAhead(false) }
        pending = nil
        standbyPlayer = nil
        switchingTo = nil
    }
}
