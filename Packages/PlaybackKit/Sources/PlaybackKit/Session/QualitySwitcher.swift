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
    func reopen(at quality: StreamQuality, from position: TimeInterval) async throws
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

/// Which stream the session plays: the original or one of the server's conversions.
///
/// - By hand: `select` reopens at the chosen quality.
/// - Repeated stalls (`StallDetector`) offer a lower quality (`suggestedQuality`), or in Auto step down.
/// - Auto (`AutoQuality`) samples the player every second and switches by itself: seamlessly when
///   the buffer is long enough (a second player opens paused ahead and takes over at that point),
///   otherwise by reopening at once.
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
    @ObservationIgnored private var preparing: Task<Void, Never>?
    /// Bumped by every preparation, so a cancelled one can't touch the state of a newer one.
    @ObservationIgnored private var preparationID = 0
    @ObservationIgnored private var handover: Task<Void, Never>?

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

    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Quality")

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
        try await run { [weak self] in try await self?.switchNow(to: quality) }
    }

    /// Auto on (from the current stream) or off (staying on the current stream).
    func setAuto(_ on: Bool) {
        isAuto = on
        suggestedQuality = nil
        auto.switched(at: now())
        if !on { cancelPending() }
        applyForwardBuffer()
    }

    func dismissSuggestion() {
        suggestedQuality = nil
    }

    // MARK: Events

    func playerStateChanged(_ newState: PlayerState) {
        defer { previousState = newState }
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
    /// that follows is neither a stall nor a reason for Auto to step down.
    func seekRequested() {
        stalls.seeked(at: now())
        lastSeekAt = now()
        cancelPending()
    }

    /// A handover due in the last second waits: it would start the new stream playing.
    func paused() {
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

    /// Reopens at `quality` from the current position (a short wait while it opens).
    private func switchNow(to quality: StreamQuality) async throws {
        guard let host, let player = host.player else { return }
        cancelPending()
        suggestedQuality = nil
        stalls.reset()
        try await host.reopen(at: quality, from: player.currentTime)
        self.quality = quality
        applyForwardBuffer()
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
    func preparedSwitch() async { await preparing?.value }
    var pendingSwitchPoint: TimeInterval? { pending?.switchAt }

    /// Opens `quality` on a second player, paused `lead` seconds ahead; `scheduleHandover` swaps
    /// to it when playback gets there. The current stream keeps playing meanwhile, without reading
    /// ahead so the new one gets the bandwidth.
    ///
    /// Cancelled by `cancelPending`: after every wait it checks, and it only ever clears state that
    /// is still its own, so a newer preparation is never disturbed.
    func prepareSeamlessSwitch(to quality: StreamQuality, lead: TimeInterval) {
        guard let host, let player = host.player else { return }
        let switchAt = player.currentTime + max(Self.minimumSeamlessLead, lead)
        player.holdReadAhead(true)
        preparationID += 1
        let id = preparationID
        preparing = Task { [weak self] in
            guard let self else { return }
            let isCurrent = { !Task.isCancelled && self.preparationID == id }
            defer { if self.preparationID == id { self.preparing = nil } }
            var created: (any PlayerAdapter)?
            var standby: StandbyStream?
            do {
                let opened = try await host.openStandby(quality, at: switchAt) { player in
                    created = player
                    if isCurrent() { self.standbyPlayer = player }
                }
                standby = opened
                guard isCurrent(), self.standbyPlayer === opened.player, let current = host.player else {
                    throw CancellationError()
                }
                var at = switchAt
                // Opening took longer than the lead: meet the stream a little ahead instead.
                if current.currentTime > at - 0.5 {
                    at = current.currentTime + 2
                    await opened.player.seek(to: at)
                    guard isCurrent() else { throw CancellationError() }
                }
                self.pending = PendingSwitch(standby: opened, switchAt: at)
            } catch {
                if let standby { host.discard(standby) }
                if let created, self.standbyPlayer === created { self.standbyPlayer = nil }
                // Cancelled: `cancelPending` already released the read-ahead.
                guard self.preparationID == id, !Task.isCancelled else { return }
                Self.logger.error("Auto quality couldn't prepare \(quality.id, privacy: .public): \(String(describing: error), privacy: .public)")
                host.player?.holdReadAhead(false)
                self.auto.switched(at: self.now())   // wait before trying again
            }
        }
    }

    /// From a time event: hands over exactly at the switch point (a timer for the last second).
    private func scheduleHandover(at time: TimeInterval) {
        guard let pending, host?.player?.state != .paused else { return }
        let remaining = pending.switchAt - time
        if remaining <= 0.02 {
            completeSwitch()
        } else if remaining <= 1, handover == nil {
            handover = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard let self, !Task.isCancelled else { return }
                self.handover = nil
                self.completeSwitch()
            }
        }
    }

    /// The standby takes over from the switch point (playing, unless the user paused).
    func completeSwitch() {
        guard let pending, let host, let old = host.player else { return }
        self.pending = nil
        handover?.cancel()
        handover = nil
        let standby = pending.standby
        host.install(standby, play: old.state != .paused)
        standbyPlayer = nil
        quality = standby.quality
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
        handover?.cancel()
        handover = nil
        if let pending {
            host?.discard(pending.standby)
        } else {
            standbyPlayer?.stop()
        }
        if hadSwitch { host?.player?.holdReadAhead(false) }
        pending = nil
        standbyPlayer = nil
    }
}
