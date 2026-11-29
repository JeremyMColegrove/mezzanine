import Foundation

/// Apple TV: the TV changing mode for a video (Dolby Vision, HDR10, the film's frame rate). HDMI
/// goes black for a second or more while it does, so the first play waits for it (`settled`):
/// otherwise the film starts and its first seconds play into a black screen.
///
/// The app's display host reports what the window's display manager does: `requested` when it
/// asks for a mode, `began`/`ended` from the manager's mode-switch notifications. A request
/// doesn't always switch (the TV is already in that mode, or Match Content is off), and the
/// switch starts a moment after the request, so `settled` gives a fresh request `startGrace` to
/// begin. Nothing here is tvOS-only: elsewhere nothing reports, and `settled` returns at once.
@MainActor
public final class DisplaySwitchGate {
    /// How long after a request a switch may still begin.
    let startGrace: Duration
    /// The longest a switch is waited for (a TV that never reports the end).
    let limit: Duration
    /// After the switch, before playing: TVs show the picture a moment after HDMI settles.
    let settleTime: Duration
    private let poll: Duration
    private var requestedAt: ContinuousClock.Instant?
    public private(set) var isSwitching = false
    private var endedAt: ContinuousClock.Instant?

    public init(startGrace: Duration = .milliseconds(1_000), limit: Duration = .seconds(10),
                settleTime: Duration = .milliseconds(300), poll: Duration = .milliseconds(50)) {
        self.startGrace = startGrace
        self.limit = limit
        self.settleTime = settleTime
        self.poll = poll
    }

    /// The display host asked the TV for a new mode.
    public func requested() {
        requestedAt = .now
    }

    /// The TV started changing mode.
    public func began() {
        isSwitching = true
        endedAt = nil
    }

    /// The TV is in the new mode.
    public func ended() {
        guard isSwitching else { return }
        isSwitching = false
        endedAt = .now
    }

    /// Returns once no mode change is pending or under way (at most `limit`).
    /// - Parameter startGrace: how long a fresh request may take to begin switching (default: the
    ///   gate's). Shorter when leaving the player, where the screen is black meanwhile.
    public func settled(startGrace: Duration? = nil) async {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        let grace = startGrace ?? self.startGrace
        // A request just made may not have started its switch yet.
        if let requestedAt {
            while !isSwitching, clock.now < requestedAt + grace, !Task.isCancelled {
                try? await Task.sleep(for: poll)
            }
        }
        while isSwitching, clock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: poll)
        }
        if let endedAt, clock.now < endedAt + settleTime, !Task.isCancelled {
            try? await Task.sleep(until: endedAt + settleTime, clock: clock)
        }
    }
}
